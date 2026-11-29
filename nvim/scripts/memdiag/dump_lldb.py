# The lldb version of dump.py, for macOS (Apple Silicon has no gdb). Same job, same JSON:
# run the program to a line and snapshot memory (stack, heap, classes, vtables, the
# constructor/destructor/new/delete trace, output), or, with MEMDIAG_TIMELINE=1, step
# through it from the start of main with a snapshot per step.
#
# Run inside lldb (its own Python has the lldb module):
#     lldb -b -o "command script import /path/dump_lldb.py" -- ./prog
# with the same MEMDIAG_* environment as dump.py. The program is built with clang
# (memdiag.lua): -fstandalone-debug instead of -femit-class-debug-always, and
# -Xclang -fdump-vtable-layouts (its output in MEMDIAG_CLASSDUMP) instead of -fdump-lang-class.
#
# The trace-log, heap and leak logic is the same as dump.py's; only how memory is read differs.
import json
import os
import re
import resource
import time

import lldb

SRC = os.environ["MEMDIAG_SRC"]
LINE = int(os.environ.get("MEMDIAG_LINE", "0") or 0)
MODE = os.environ.get("MEMDIAG_AFTER", "0")
AFTER = MODE == "1"
AT_END = MODE == "2"
LOG = os.environ["MEMDIAG_LOG"]
OUT = os.environ["MEMDIAG_OUT"]
STDOUT = os.environ["MEMDIAG_STDOUT"]
TIMELINE = os.environ.get("MEMDIAG_TIMELINE") == "1"
MAINEND = int(os.environ.get("MEMDIAG_MAINEND", "0") or 0)

MAX_DEPTH = 6
MAX_ELEMS = 8
MAX_NODES = 600
MAX_EVENTS = 80

try:
    cpu = 30 if TIMELINE else 5
    resource.setrlimit(resource.RLIMIT_CPU, (cpu, cpu + 1))
    resource.setrlimit(resource.RLIMIT_FSIZE, (32 << 20, 32 << 20))
except Exception:
    pass

result = {"stop": {}, "frames": [], "globals": [], "heap": [], "classes": [],
          "events": [], "output": "", "notes": []}

dbg = target = process = None
SRC_REAL = os.path.realpath(SRC)


def same_file(fs):
    """Is this SBFileSpec the user's source file?"""
    try:
        if not fs or not fs.IsValid():
            return False
        p = os.path.join(fs.GetDirectory() or "", fs.GetFilename() or "")
        return p == SRC or os.path.realpath(p) == SRC_REAL
    except Exception:
        return False


PRETTY = [
    (re.compile(r"std::__cxx11::basic_string<char, std::char_traits<char>, std::allocator<char> ?>"), "std::string"),
    (re.compile(r"std::(__1::)?basic_string<char, std::(__1::)?char_traits<char>, std::(__1::)?allocator<char> ?>"), "std::string"),
    (re.compile(r"std::__cxx11::"), "std::"),
    (re.compile(r"std::__1::"), "std::"),
    (re.compile(r", std::allocator<[^<>]*(<[^<>]*>)?[^<>]*> ?>"), ">"),
    (re.compile(r", std::default_delete<[^<>]*(<[^<>]*>)?[^<>]*> ?>"), ">"),
]
LIB_PREFIXES = ("std::", "__gnu_cxx::", "__cxx11::", "__1::")


def pretty(s):
    s = str(s)
    for rx, rep in PRETTY:
        s = rx.sub(rep, s)
    return s


def short(s, n=60):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[: n - 1] + "…"


# ---------------------------------------------------------------- symbols & lines
_fn_cache = {}


def fn_at(pc):
    """(name, line, is_user) for a code address."""
    if pc in _fn_cache:
        return _fn_cache[pc]
    name, line, user = None, 0, False
    try:
        a = target.ResolveLoadAddress(pc)
        f = a.GetFunction()
        if f and f.IsValid():
            name = f.GetDisplayName() or f.GetName()
            user = same_file(a.GetLineEntry().GetFileSpec()) or same_file(f.GetStartAddress().GetLineEntry().GetFileSpec())
        else:
            s = a.GetSymbol()
            if s and s.IsValid():
                name = s.GetDisplayName() or s.GetName()
        le = a.GetLineEntry()
        if le and le.IsValid():
            line = le.GetLine()
    except Exception:
        pass
    if name and "(" not in name and user:
        name += "()"
    _fn_cache[pc] = (pretty(name) if name else None, line, user)
    return _fn_cache[pc]


def symbol_name(addr):
    try:
        s = target.ResolveLoadAddress(addr).GetSymbol()
        if s and s.IsValid():
            return s.GetDisplayName() or s.GetName()
    except Exception:
        pass
    return None


def vtable_owner(ptr):
    name = symbol_name(ptr) or ""
    m = re.match(r"vtable for (.+)", name)
    return m.group(1) if m else None


def read_ptr(addr):
    err = lldb.SBError()
    v = process.ReadPointerFromMemory(addr, err)
    return None if err.Fail() else v


# ---------------------------------------------------------------- values
refs = []            # (address, SBType of what's there, label of who points)
lib_buffers = {}     # heap address -> owner description (vector/string buffers)
node_count = 0

TC = lldb
STRUCTS = (lldb.eTypeClassStruct, lldb.eTypeClassClass, lldb.eTypeClassUnion)


def canon(t):
    try:
        return t.GetCanonicalType()
    except Exception:
        return t


def tname(t):
    name = t.GetDisplayTypeName() or t.GetName() or "?"
    if "::__" in name:  # a library-internal alias (std::__detail::__unique_ptr_t<T>): the real name reads better
        name = canon(t).GetName() or name
    return pretty(name)


def is_lib_type(t):
    name = canon(t).GetName() or ""
    return name.startswith(LIB_PREFIXES)


def is_char(t):
    t = canon(t)
    return t.GetTypeClass() == lldb.eTypeClassBuiltin and t.GetByteSize() == 1


def addr_of(v):
    try:
        a = v.GetLoadAddress()
        return a if a != lldb.LLDB_INVALID_ADDRESS else None
    except Exception:
        return None


def value_at(name, addr, t):
    return target.CreateValueFromAddress(name, lldb.SBAddress(addr, target), t)


def first_child(v, *names):
    for n in names:
        c = v.GetChildMemberWithName(n)
        if c and c.IsValid():
            return c
    return None


def note_lib_buffer(val, owner):
    """Remember which heap buffer belongs to a std::vector / std::string; for a vector,
    return (start, count, cap, element type) so its user-typed elements can be drawn."""
    name = canon(val.GetType()).GetName() or ""
    raw = val.GetNonSyntheticValue()
    try:
        if re.match(r"std::(__1::)?vector<", name):
            elem = canon(val.GetType()).GetTemplateArgumentType(0)
            esz = max(1, elem.GetByteSize())
            impl = first_child(raw, "_M_impl")
            if impl:  # libstdc++
                start = impl.GetChildMemberWithName("_M_start").GetValueAsUnsigned()
                finish = impl.GetChildMemberWithName("_M_finish").GetValueAsUnsigned()
                cap = impl.GetChildMemberWithName("_M_end_of_storage").GetValueAsUnsigned()
            else:  # libc++
                start = first_child(raw, "__begin_").GetValueAsUnsigned()
                finish = first_child(raw, "__end_").GetValueAsUnsigned()
                capv = first_child(raw, "__cap_", "__end_cap_")
                cap = capv.GetValueAsUnsigned() if capv and capv.GetNumChildren() == 0 else finish
                if capv and capv.GetNumChildren() > 0:  # compressed pair
                    cap = capv.GetChildAtIndex(0).GetChildAtIndex(0).GetValueAsUnsigned() or finish
            if start:
                lib_buffers[start] = "buffer of %s" % owner
            return start, (finish - start) // esz, (cap - start) // esz, elem
        if "basic_string<" in name:
            p = 0
            dp = first_child(raw, "_M_dataplus")
            if dp:  # libstdc++
                p = dp.GetChildMemberWithName("_M_p").GetValueAsUnsigned()
            else:  # libc++, long mode
                for path in (("__rep_", "__l", "__data_"), ("__r_", "__value_", "__l", "__data_")):
                    v = raw
                    for part in path:
                        v = v.GetChildMemberWithName(part) if v and v.IsValid() else None
                        if v is not None and not v.IsValid():
                            v = None
                    if v is None and path[0] == "__r_":
                        try:  # compressed pair: first member
                            v = raw.GetChildMemberWithName("__r_").GetChildAtIndex(0).GetChildMemberWithName("__value_")
                            v = v.GetChildMemberWithName("__l").GetChildMemberWithName("__data_")
                        except Exception:
                            v = None
                    if v is not None and v.IsValid():
                        p = v.GetValueAsUnsigned()
                        break
            here = addr_of(val) or 0
            if p and not (here <= p < here + max(1, val.GetByteSize())):
                lib_buffers[p] = "characters of %s" % owner
    except Exception:
        pass
    return None


def text_of(v):
    s = v.GetSummary()
    if s:
        return s
    s = v.GetValue()
    if s is not None:
        return s
    return ""


def node(name, val, depth, owner, offset=None):
    global node_count
    node_count += 1
    t = val.GetType()
    st = canon(t)
    tc = st.GetTypeClass()
    n = {"name": name, "type": tname(t), "size": st.GetByteSize() if tc != lldb.eTypeClassFunction else 0}
    if offset is not None:
        n["off"] = offset
    a = addr_of(val)
    if a is not None:
        n["addr"] = a
    if node_count > MAX_NODES:
        n["kind"], n["value"] = "more", "…"
        return n
    try:
        if tc == lldb.eTypeClassReference or st.IsReferenceType():
            target_v = val.Dereference()
            n["kind"] = "ref"
            n["target"] = addr_of(target_v) or val.GetValueAsUnsigned()
            tt = canon(target_v.GetType())
            if tt.GetTypeClass() in STRUCTS and not is_lib_type(tt):
                dyn = target_v.GetDynamicValue(lldb.eDynamicDontRunTarget)
                n["value"] = tname(dyn.GetType() if dyn and dyn.IsValid() else tt)
            else:
                n["value"] = short(text_of(target_v))
        elif tc == lldb.eTypeClassPointer:
            p = val.GetValueAsUnsigned()
            n["kind"] = "ptr"
            n["ptr"] = p
            pt = canon(st.GetPointeeType())
            if p == 0:
                n["value"] = "nullptr"
            elif pt.GetTypeClass() == lldb.eTypeClassFunction:
                n["value"] = "→ " + (fn_at(p)[0] or hex(p))
            elif is_char(pt):
                s = val.GetSummary()
                n["value"] = short(s, 42) if s else hex(p)
                refs.append((p, pt, owner))
            else:
                pointee = pt
                if pt.GetTypeClass() in STRUCTS:
                    dyn = val.GetDynamicValue(lldb.eDynamicDontRunTarget)
                    if dyn and dyn.IsValid():
                        dp = canon(dyn.GetType()).GetPointeeType()
                        if dp and dp.IsValid() and (dp.GetName() or "") != (pt.GetName() or ""):
                            pointee = canon(dp)
                            n["dyn"] = tname(pointee)
                refs.append((p, pointee, owner))
        elif tc in STRUCTS:
            if is_lib_type(st):
                n["kind"] = "lib"
                sname = st.GetName() or ""
                n["value"] = short(pretty(text_of(val) or tname(t)), 70)
                if "unique_ptr" in sname or "shared_ptr" in sname:
                    pv = val.GetChildMemberWithName("pointer")
                    if not (pv and pv.IsValid()):
                        pv = val.GetChildAtIndex(0) if val.GetNumChildren() else None
                    p = pv.GetValueAsUnsigned() if pv is not None and pv.IsValid() else 0
                    n["kind"], n["ptr"] = "ptr", p
                    n["smart"] = pretty(sname.split("<")[0])
                    try:
                        pointee = canon(st.GetTemplateArgumentType(0))
                        n["pointee"] = tname(pointee)
                        if p:
                            refs.append((p, pointee, owner))
                    except Exception:
                        pass
                    m = re.search(r"strong=(\d+)|use_count=(\d+)|use count (\d+)", n["value"])
                    if m:
                        n["count"] = int(next(g for g in m.groups() if g))
                vec = note_lib_buffer(val, owner)
                if vec and depth < MAX_DEPTH:
                    start, count, cap, elem = vec
                    es = canon(elem)
                    n["len"], n["cap"] = count, cap
                    if es.GetTypeClass() in STRUCTS + (lldb.eTypeClassPointer,) and not is_lib_type(es):
                        kids = []
                        esz = max(1, es.GetByteSize())
                        for i in range(min(count, MAX_ELEMS)):
                            kids.append(node("[%d]" % i, value_at("[%d]" % i, start + i * esz, es), depth + 1, owner))
                        n["children"] = kids
                        n["heapkids"] = True
            else:
                n["kind"] = "obj"
                dyn = val.GetDynamicValue(lldb.eDynamicDontRunTarget)
                if dyn and dyn.IsValid():
                    dn = canon(dyn.GetType()).GetName() or ""
                    if dn and dn != (st.GetName() or ""):
                        n["dyn"] = pretty(dn)
                if depth >= MAX_DEPTH:
                    n["value"] = "{…}"
                    return n
                kids = []
                for i in range(st.GetNumberOfDirectBaseClasses()):
                    b = st.GetDirectBaseClassAtIndex(i)
                    off = b.GetOffsetInBytes()
                    k = node(tname(b.GetType()), val.CreateChildAtOffset(tname(b.GetType()), off, b.GetType()),
                             depth + 1, owner, off)
                    k["kind"] = "base"
                    kids.append(k)
                for i in range(st.GetNumberOfFields()):
                    f = st.GetFieldAtIndex(i)
                    fname = f.GetName() or "?"
                    off = f.GetOffsetInBytes()
                    if fname.startswith("_vptr"):
                        vp = read_ptr((a or 0) + off) if a is not None else None
                        kids.append({"name": "vptr", "kind": "vptr", "off": off, "size": 8,
                                     "type": "vtable*", "value": vtable_owner(vp) if vp else None})
                    else:
                        kids.append(node(fname, val.CreateChildAtOffset(fname, off, f.GetType()), depth + 1, owner, off))
                # clang keeps the vptr out of the field list: it's at offset 0 of a dynamic class
                # that has no dynamic base (where the base's subobject already shows it)
                if a is not None and is_dynamic(st) and not any(k.get("kind") == "vptr" for k in kids) \
                        and not any(is_dynamic(canon(st.GetDirectBaseClassAtIndex(i).GetType()))
                                    for i in range(st.GetNumberOfDirectBaseClasses())):
                    vp = read_ptr(a)
                    kids.insert(0, {"name": "vptr", "kind": "vptr", "off": 0, "size": 8, "type": "vtable*",
                                    "value": vtable_owner(vp) if vp else None})
                n["children"] = kids
        elif tc == lldb.eTypeClassArray:
            n["kind"] = "array"
            et = canon(st.GetArrayElementType())
            count = st.GetByteSize() // max(1, et.GetByteSize())
            if is_char(et):
                n["value"] = short(text_of(val), 50)
            else:
                kids = []
                for i in range(min(count, MAX_ELEMS)):
                    kids.append(node("[%d]" % i, val.GetChildAtIndex(i), depth + 1, owner, i * et.GetByteSize()))
                if count > MAX_ELEMS:
                    kids.append({"name": "…", "kind": "more", "value": "%d more" % (count - MAX_ELEMS)})
                n["children"] = kids
        else:
            n["kind"] = "val"
            v = val.GetValue()
            if v is None:
                v = val.GetSummary() or ""
                if val.GetError().Fail():
                    n["kind"], v = "bad", "<can't read memory>"
            n["value"] = short(v, 50)
    except Exception as e:  # noqa: BLE001
        n.setdefault("kind", "val")
        n["value"] = "<%s>" % short(e, 40)
    return n


_dyn_cache = {}


def is_dynamic(t):
    """Does this class have a vtable (virtual functions, or a base that does)?"""
    key = t.GetName()
    if key in _dyn_cache:
        return _dyn_cache[key]
    _dyn_cache[key] = False
    dyn = vtable_symbol(key) is not None
    if not dyn:
        try:
            desc = type_lookup(key)
            dyn = "virtual" in desc
        except Exception:
            pass
    _dyn_cache[key] = dyn
    return dyn


# ---------------------------------------------------------------- classes
def command(cmd):
    ret = lldb.SBCommandReturnObject()
    dbg.GetCommandInterpreter().HandleCommand(cmd, ret)
    return ret.GetOutput() or ""


_lookup_cache = {}


def type_lookup(name):
    if name not in _lookup_cache:
        _lookup_cache[name] = command("type lookup %s" % (name if re.match(r"^[\w:]+$", name) else "'%s'" % name))
    return _lookup_cache[name]


_vt_syms = None


def vtable_symbol(cls):
    global _vt_syms
    if _vt_syms is None:
        _vt_syms = {}
        for m in target.module_iter():
            for i in range(m.GetNumSymbols()):
                s = m.GetSymbolAtIndex(i)
                nm = s.GetDisplayName() or s.GetName() or ""
                if nm.startswith("vtable for "):
                    a = s.GetStartAddress().GetLoadAddress(target)
                    if a != lldb.LLDB_INVALID_ADDRESS:
                        _vt_syms[nm[len("vtable for "):]] = a
    return _vt_syms.get(cls)


def user_types():
    """Your classes, in source order: found in the source file, then looked up in the program."""
    out, seen = [], set()
    try:
        with open(SRC, errors="replace") as fh:
            text = fh.read()
    except OSError:
        return out
    text_nc = re.sub(r"//[^\n]*", "", text)
    for m in re.finditer(r"\b(class|struct|union)\s+([A-Za-z_]\w*)\s*(final\s*)?(:[^;{]*)?\{", text_nc):
        name = m.group(2)
        if name in seen:
            continue
        seen.add(name)
        t = target.FindFirstType(name)
        if not t or not t.IsValid() or t.GetByteSize() == 0 and t.GetNumberOfFields() == 0:
            continue
        line = text_nc.count("\n", 0, m.start()) + 1
        out.append((line, canon(t), m.group(1)))
    return out


VT_COUNTS = {}
try:
    with open(os.environ.get("MEMDIAG_CLASSDUMP", ""), errors="replace") as fh:
        for m in re.finditer(r"^Vtable for '(.+?)' \((\d+) entries\)", fh.read(), re.M):
            VT_COUNTS.setdefault(m.group(1).strip(), int(m.group(2)))
except OSError:
    pass


def vtable_entries(cls):
    vt = vtable_symbol(cls)
    if vt is None:
        return None
    base = vt + 16  # skip offset-to-top and typeinfo
    want = VT_COUNTS.get(cls)
    slots = []
    for i in range((want - 2) if want else 64):
        p = read_ptr(base + 8 * i)
        if p is None:
            break
        if p == 0:
            slots.append(None)
            continue
        name = fn_at(p)[0]
        if not name or name.startswith(("vtable for", "typeinfo for", "VTT for")):
            break
        slots.append("= 0 (pure virtual)" if name.startswith("__cxa_pure_virtual") else name)
    if want is None:
        while slots and slots[-1] is None:
            slots.pop()
    out = []
    for e in slots:
        e = "(abstract destructor)" if e is None else e
        if out and out[-1] == e and ("~" in e or e == "(abstract destructor)"):
            continue
        out.append(e)
    return out


def class_info(line, t, keyword):
    name = t.GetName()
    tc = t.GetTypeClass()
    info = {"name": name, "line": line, "size": t.GetByteSize(),
            "kind": keyword if keyword in ("class", "struct", "union") else "struct",
            "bases": [], "fields": [], "methods": [], "vtable": None}
    access, base_access = {}, {}
    try:
        text = type_lookup(name)
        lines = text.split("\n")
        head_i = next(i for i, l in enumerate(lines) if re.match(r"\s*(class|struct|union)\b", l))
        head = lines[head_i]
        m = re.search(r":\s*(.*?)\s*\{", head)
        if m:
            for part in re.split(r",\s*(?![^<]*>)", m.group(1)):
                bits = part.split()
                if bits:
                    base_access[" ".join(b for b in bits if b not in ("public", "private", "protected", "virtual"))] = \
                        " ".join(b for b in bits if b in ("public", "private", "protected", "virtual"))
        current = "private" if info["kind"] == "class" else "public"
        depth = 0
        for raw in lines[head_i + 1:]:
            s = raw.strip()
            if s in ("public:", "private:", "protected:"):
                current = s[:-1]
                continue
            if not s or s.startswith("}") or s.startswith("typedef") or s.startswith("using"):
                continue
            if "(" in s:
                sig = s.rstrip(";").strip()
                sig = re.sub(r"\s*=\s*default$|\s*=\s*delete$", "", sig)
                sig = pretty(re.sub(r"\(void\)", "()", sig))
                info["methods"].append({"sig": sig, "access": current, "virtual": sig.startswith("virtual")})
            else:
                fm = re.search(r"([A-Za-z_]\w*)(\[[^\]]*\])*;$", s)
                if fm:
                    access[fm.group(1)] = current
                    if s.startswith("static"):
                        info["fields"].append({"name": fm.group(1), "type": s[7:].rsplit(" ", 1)[0], "static": True,
                                               "access": current})
    except Exception:
        pass
    has_vptr_field = False
    for i in range(t.GetNumberOfDirectBaseClasses()):
        b = t.GetDirectBaseClassAtIndex(i)
        bn = canon(b.GetType()).GetName()
        info["bases"].append({"name": bn, "off": b.GetOffsetInBytes(),
                              "size": b.GetType().GetByteSize(), "access": base_access.get(bn, "")})
    for i in range(t.GetNumberOfFields()):
        f = t.GetFieldAtIndex(i)
        fn = f.GetName() or "?"
        if fn.startswith("_vptr"):
            has_vptr_field = True
            info["fields"].append({"name": "vptr", "type": "vtable*", "off": f.GetOffsetInBytes(), "size": 8, "vptr": True})
        else:
            info["fields"].append({"name": fn, "type": tname(f.GetType()), "off": f.GetOffsetInBytes(),
                                   "size": f.GetType().GetByteSize(), "access": access.get(fn, "")})
    if not has_vptr_field and is_dynamic(t) and not any(
            is_dynamic(canon(t.GetDirectBaseClassAtIndex(i).GetType())) for i in range(t.GetNumberOfDirectBaseClasses())):
        info["fields"].insert(0, {"name": "vptr", "type": "vtable*", "off": 0, "size": 8, "vptr": True})
    vt = vtable_entries(name)
    if vt is not None:
        info["vtable"] = vt
    elif any(m["virtual"] for m in info["methods"]):
        info["vtable"] = []
    return info


def classes():
    try:
        return [class_info(line, t, kw) for line, t, kw in user_types()]
    except Exception as e:  # noqa: BLE001
        result["notes"].append("classes: " + short(e, 60))
        return []


# ---------------------------------------------------------------- run control
stop = {"reason": None}


def thread():
    return process.GetSelectedThread() if process else None


def is_alive():
    return process is not None and process.IsValid() and process.GetState() in (lldb.eStateStopped, lldb.eStateRunning)


def note_stop():
    """Record why the program stopped (breakpoint / crash / exit)."""
    if not process or not process.IsValid():
        stop["reason"] = "exited"
        return
    st = process.GetState()
    if st == lldb.eStateExited:
        stop["reason"] = "exited"
        stop["code"] = process.GetExitStatus()
        return
    th = thread()
    r = th.GetStopReason() if th else lldb.eStopReasonNone
    if r == lldb.eStopReasonBreakpoint:
        stop["reason"] = "breakpoint"
        stop["bps"] = [th.GetStopReasonDataAtIndex(i) for i in range(0, th.GetStopReasonDataCount(), 2)]
    elif r == lldb.eStopReasonSignal:
        sig = th.GetStopReasonDataAtIndex(0)
        stop["reason"], stop["signal"] = "signal", process.GetUnixSignals().GetSignalAsCString(sig) or "SIG%d" % sig
    elif r == lldb.eStopReasonException:
        desc = th.GetStopDescription(200) or ""
        sig = "SIGSEGV" if "BAD_ACCESS" in desc else "SIGILL" if "BAD_INSTRUCTION" in desc \
            else "SIGFPE" if "ARITHMETIC" in desc else "SIGTRAP" if "BREAKPOINT" in desc else "SIGABRT"
        stop["reason"], stop["signal"] = "signal", sig
    else:
        stop["reason"] = stop["reason"] or "stopped"


def main_function():
    for ctx in target.FindFunctions("main"):
        f = ctx.GetFunction()
        if f and f.IsValid():
            return f
    return None


def main_end_line():
    f = main_function()
    if not f:
        return None
    lo = f.GetStartAddress().GetFileAddress()
    hi = f.GetEndAddress().GetFileAddress()
    cu = f.GetStartAddress().GetCompileUnit()
    best = None
    for i in range(cu.GetNumLineEntries()):
        le = cu.GetLineEntryAtIndex(i)
        a = le.GetStartAddress().GetFileAddress()
        if lo <= a < hi and le.GetLine() and same_file(le.GetFileSpec()):
            best = max(best or 0, le.GetLine())
    return best


EPILOGUE = ("leave", "pop", "ldp", "add", "mov", "ldr", "autiasp", "retab")


def epilogue_addr(func):
    """Address of the first instruction that tears the function's frame down (x86-64 or
    arm64), or None if it never returns (an endless loop)."""
    insns = func.GetInstructions(target)
    n = insns.GetSize()
    rets = [i for i in range(n) if (insns.GetInstructionAtIndex(i).GetMnemonic(target) or "").startswith("ret")]
    if not rets:
        return None
    k = rets[-1]
    while k > 0:
        ins = insns.GetInstructionAtIndex(k - 1)
        mn = ins.GetMnemonic(target) or ""
        ops = (ins.GetOperands(target) or "").replace(" ", "")
        frame_op = mn == "leave" or (mn == "pop" and "bp" in ops) or (mn == "ldp" and "x29" in ops) \
            or (mn in ("add", "mov", "sub") and ops.startswith("sp,")) or mn in ("autiasp", "autibsp")
        if not frame_op:
            break
        k -= 1
    return insns.GetInstructionAtIndex(k).GetAddress()  # an SBAddress: still valid before launch


def run_to_epilogue():
    """From a breakpoint in a function, run on to just before its stack frame is torn down."""
    global where
    try:
        addr = epilogue_addr(thread().GetFrameAtIndex(0).GetFunction())
        if addr is None:
            return
        bp = target.BreakpointCreateBySBAddress(addr)
        process.Continue()
        target.BreakpointDelete(bp.GetID())
        note_stop()
        where = "fnend"
    except Exception:
        pass


def user_line():
    """(line, function, newest) for the innermost frame in your code."""
    th = thread()
    if not th:
        return 0, "", False
    for i in range(th.GetNumFrames()):
        fr = th.GetFrameAtIndex(i)
        le = fr.GetLineEntry()
        f = fr.GetFunction()
        if f and f.IsValid() and same_file(le.GetFileSpec()):
            name = f.GetDisplayName() or f.GetName() or ""
            if not name.startswith(LIB_PREFIXES):
                return le.GetLine(), pretty(name if "(" in name else name + "()"), i == 0
    return 0, "", False


def read_output():
    try:
        with open(STDOUT, errors="replace") as fh:
            return fh.read(4000)
    except OSError:
        return ""


# ---------------------------------------------------------------- one snapshot
where = "end"


def collect(alive):
    global node_count
    refs.clear()
    lib_buffers.clear()
    node_count = 0
    if alive:
        th = thread()
        first_user = True
        for fi in range(min(th.GetNumFrames(), 40)):
            fr = th.GetFrameAtIndex(fi)
            f = fr.GetFunction()
            le = fr.GetLineEntry()
            user = f and f.IsValid() and same_file(le.GetFileSpec()) and \
                not (f.GetDisplayName() or "").startswith(LIB_PREFIXES)
            if not user:
                if not result["frames"]:
                    nm = fr.GetDisplayFunctionName() or fr.GetFunctionName() or "??"
                    result["stop"]["inside"] = pretty(nm)
                continue
            fline = le.GetLine()
            fname = f.GetDisplayName() or f.GetName()
            fname = pretty(fname if "(" in fname else fname + "()")
            entry = {"fn": fname, "line": fline, "vars": []}
            seen = set()
            vals = []
            for is_arg, vlist in ((True, fr.GetVariables(True, False, False, True)),
                                  (False, fr.GetVariables(False, True, True, True))):
                for i in range(vlist.GetSize()):
                    v = vlist.GetValueAtIndex(i)
                    nm = v.GetName()
                    if not nm or nm in seen:
                        continue
                    decl = v.GetDeclaration()
                    dline = decl.GetLine() if decl and decl.IsValid() else 0
                    static = v.GetValueType() in (lldb.eValueTypeVariableStatic, lldb.eValueTypeVariableGlobal)
                    if static and not same_file(decl.GetFileSpec()):
                        continue
                    if static and v.GetValueType() == lldb.eValueTypeVariableGlobal:
                        continue  # globals are listed on their own
                    if not is_arg and not static:
                        if first_user and dline >= fline and stop["reason"] != "signal" and where != "fnend":
                            continue  # declared on or after the paused line: not made yet
                        if not first_user and dline > fline:
                            continue
                    seen.add(nm)
                    vals.append((0 if is_arg else 1, dline, is_arg, static, v))
            vals.sort(key=lambda x: (x[0], x[1]))
            for _, dline, is_arg, static, v in vals:
                nm = v.GetName()
                label = "%s in %s()" % (nm, fname.split("(")[0])
                n = node(nm, v, 0, label)
                if is_arg:
                    n["arg"] = True
                    if nm == "this" and n.get("ptr"):
                        try:
                            obj = v.GetDynamicValue(lldb.eDynamicDontRunTarget).Dereference()
                            n["children"] = node("*this", obj, 1, "this").get("children")
                        except Exception:
                            pass
                if static:
                    n["static"] = True
                if not first_user and dline == fline and not is_arg:
                    n["building"] = True
                entry["vars"].append(n)
            result["frames"].append(entry)
            first_user = False
            if fname.startswith("main("):
                break

        if stop["reason"] == "signal" and result["frames"]:
            result["stop"]["line"] = result["frames"][0]["line"]

        # globals: file-scope variables of your source file
        try:
            fr = th.GetFrameAtIndex(0)
            gl = fr.GetVariables(False, False, True, False)
            for i in range(gl.GetSize()):
                v = gl.GetValueAtIndex(i)
                if v.GetValueType() != lldb.eValueTypeVariableGlobal and v.GetValueType() != lldb.eValueTypeVariableStatic:
                    continue
                d = v.GetDeclaration()
                if not same_file(d.GetFileSpec()) or not d.GetLine():
                    continue
                if any(g["name"] == (v.GetName() or "").lstrip(":") for g in result["globals"]):
                    continue
                gname = (v.GetName() or "").lstrip(":")
                result["globals"].append(node(gname, v, 0, "global " + gname))
            result["globals"].sort(key=lambda n: n["name"])
        except Exception:
            pass

    # ------------------------------------------------------------ trace log & heap (as dump.py)
    blocks, freed, events = {}, {}, []
    hid = 0
    calls = []

    def call_depth():
        return sum(1 for c in calls if c[1])

    def hexarg(parts, i):
        try:
            return int(parts[i], 16) if len(parts) > i else 0
        except ValueError:
            return 0

    def site(caller, c2):
        name, line, user = fn_at(caller - 1)
        if c2 and (not user or (name and "::~" in name)):
            n2, l2, u2 = fn_at(c2 - 1)
            if u2:
                return l2, True
        return line, user

    try:
        with open(LOG) as fh:
            lines = fh.readlines()
    except OSError:
        lines = []
    for raw in lines:
        parts = raw.split()
        if not parts:
            continue
        kind = parts[0]
        try:
            if kind == "N" and len(parts) >= 4:
                addr, size, caller = int(parts[1], 16), int(parts[2]), int(parts[3], 16)
                name, _, direct = fn_at(caller - 1)
                line, from_user = site(caller, hexarg(parts, 4))
                b = {"addr": addr, "size": size, "line": line if from_user else 0, "user": direct, "in": name}
                if direct:
                    hid += 1
                    b["id"] = "H%d" % hid
                    events.append({"k": "new", "d": call_depth(), "id": b["id"], "size": size, "line": line})
                blocks[addr] = b
                freed.pop(addr, None)
            elif kind == "D" and len(parts) >= 3:
                addr, caller = int(parts[1], 16), int(parts[2], 16)
                b = blocks.pop(addr, None)
                line, user = site(caller, hexarg(parts, 3))
                if b is not None and b.get("id"):
                    freed[addr] = {"line": line, "id": b["id"], "size": b["size"]}
                    events.append({"k": "delete", "d": call_depth(), "id": b["id"], "line": line})
                elif b is None and user:
                    events.append({"k": "badfree", "d": call_depth(), "line": line, "addr": addr})
            elif kind == "E":
                name, line, user = fn_at(int(parts[1], 16))
                # clang instruments library code inlined into your file too: only your functions count
                show = bool(name) and user and not (calls and calls[-1][0] == name and "::~" in name)
                if show:
                    events.append({"k": "call", "d": call_depth(), "fn": name})
                calls.append([name, show])
            elif kind == "X":
                if calls:
                    calls.pop()
        except ValueError:
            continue
    result["events_total"] = len(events)
    if len(events) > MAX_EVENTS:
        result["notes"].append("trace: showing the last %d of %d events" % (MAX_EVENTS, len(events)))
        events = events[-MAX_EVENTS:]
    result["events"] = events

    if alive:
        def find_block(p):
            b = blocks.get(p)
            if b is not None:
                return b
            for b in blocks.values():
                if b["addr"] <= p < b["addr"] + b["size"]:
                    return b
            return None

        typed = set()
        i = 0
        while i < len(refs) and i < 2000:
            p, t, owner = refs[i]
            i += 1
            b = find_block(p)
            if b is None:
                continue
            b.setdefault("from", [])
            if owner not in b["from"]:
                b["from"].append(owner)
            if b["addr"] in typed:
                continue
            if not b["user"]:
                ts = canon(t)
                if ts.GetTypeClass() not in STRUCTS or is_lib_type(ts):
                    continue
                hid += 1
                b["user"], b["id"] = True, "H%d" % hid
                b["via"] = (b.get("in") or "").split("<")[0]
                if b.get("line"):
                    b["via"] += " on line %d" % b["line"]
            typed.add(b["addr"])
            try:
                es = canon(t)
                esize = max(1, es.GetByteSize())
                count = (b["addr"] + b["size"] - p) // esize
                b["type"] = tname(es)
                if p != b["addr"]:
                    b["cookie"] = p - b["addr"]
                if count > 1:
                    b["count"] = count
                    b["items"] = [node("[%d]" % j, value_at("[%d]" % j, p + j * esize, es), 1, "%s[%d]" % (b["id"], j))
                                  for j in range(min(count, MAX_ELEMS))]
                else:
                    b["obj"] = node(b["id"], value_at(b["id"], p, es), 1, "*%s" % b["id"])
            except Exception as e:  # noqa: BLE001
                b["err"] = short(e, 40)
        heap = []
        for b in sorted(blocks.values(), key=lambda b: b["addr"]):
            if not b["user"]:
                b["owner"] = lib_buffers.get(b["addr"])
            heap.append(b)
        result["heap"] = heap
        result["freed"] = [dict(v, addr=k) for k, v in freed.items()]
    else:
        result["heap"] = [b for b in blocks.values() if b["user"]]
        result["leaked_at_exit"] = True


# ---------------------------------------------------------------- main
def run(debugger):
    global dbg, target, process, where
    dbg = debugger
    dbg.SetAsync(False)
    for cmd in ("settings set target.process.thread.step-avoid-regexp ^(std|__gnu_cxx|__1)::",
                "settings set target.process.thread.step-in-avoid-nodebug true",
                "settings set target.load-script-from-symbol-file false",
                "settings set auto-confirm true"):
        command(cmd)
    target = dbg.GetSelectedTarget()
    if not target or not target.IsValid():
        raise RuntimeError("no target")

    end_line = main_end_line()
    end_addr = None
    if MAINEND and end_line != MAINEND:
        # clang gives main's `}` no line of its own after a final `return` (gcc does): stop at
        # main's epilogue instead, if main returns at all (an endless loop never gets there)
        f = main_function()
        a = epilogue_addr(f) if f and end_line and end_line < MAINEND else None
        if a is not None:
            end_addr, end_line = a, MAINEND
        else:
            end_line = None
    line = LINE
    if TIMELINE:
        end_line, end_addr, line = None, None, 0
        target.BreakpointCreateByName("main")
    spec = lldb.SBFileSpec(SRC, False)
    if end_addr is not None:
        end_bp = target.BreakpointCreateBySBAddress(end_addr)
    else:
        end_bp = target.BreakpointCreateByLocation(spec, end_line) if end_line else None
    cursor_bp = None
    if line and line != end_line:
        cursor_bp = target.BreakpointCreateByLocation(spec, line)
        if cursor_bp.GetNumLocations() == 0:
            target.BreakpointDelete(cursor_bp.GetID())
            cursor_bp = None

    for path in (LOG, STDOUT):
        try:
            os.remove(path)
        except OSError:
            pass

    info = lldb.SBLaunchInfo([])
    info.SetWorkingDirectory(os.getcwd())
    info.SetEnvironmentEntries(["%s=%s" % kv for kv in os.environ.items()], False)
    info.AddOpenFileAction(0, "/dev/null", True, False)
    info.AddOpenFileAction(1, STDOUT, False, True)
    info.AddOpenFileAction(2, STDOUT, False, True)
    err = lldb.SBError()
    process = target.Launch(info, err)
    if err.Fail() or not process or not process.IsValid():
        why = short(err.GetCString() or "", 60)
        hint = " (macOS: run `sudo DevToolsSecurity -enable` once to let lldb run programs)" \
            if os.uname().sysname == "Darwin" else ""
        raise RuntimeError("couldn't start the program: " + why + hint)
    note_stop()

    if TIMELINE:
        return timeline()

    where = "end"
    if stop["reason"] == "breakpoint":
        hit = stop.get("bps", [])
        if cursor_bp is not None and cursor_bp.GetID() in hit:
            where = "line"
            if AFTER:
                thread().StepOver()
                note_stop()
            elif AT_END:
                run_to_epilogue()
        if end_bp is not None:
            end_bp.SetEnabled(False)

    alive = is_alive()
    if not alive and stop["reason"] != "signal":
        stop["reason"] = "exited"
    collect(alive)
    result["classes"] = classes()
    result["output"] = read_output()
    result["stop"].update({"reason": stop["reason"], "where": where, "signal": stop.get("signal"),
                           "code": stop.get("code"), "end_line": end_line})
    if alive and result["frames"]:
        result["stop"].setdefault("line", result["frames"][0]["line"])
    with open(OUT, "w") as fh:
        json.dump(result, fh)


def at_line_start():
    th = thread()
    if not th:
        return False
    fr = th.GetFrameAtIndex(0)
    le = fr.GetLineEntry()
    f = fr.GetFunction()
    if not (f and f.IsValid() and same_file(le.GetFileSpec())):
        return False
    return le.GetStartAddress().GetLoadAddress(target) == fr.GetPC()


def timeline():
    global where
    where = "line"
    max_steps = int(os.environ.get("MEMDIAG_MAXSTEPS", "300") or 300)
    t0 = time.time()
    steps, truncated = [], False
    # The program starts stopped at main's breakpoint.
    while is_alive():
        if len(steps) >= max_steps or time.time() - t0 > 20:
            truncated = True
            break
        line, fn, _ = user_line()
        for k in ("frames", "globals", "heap", "freed", "events"):
            result[k] = []
        result["notes"] = []
        stop["reason"] = "breakpoint"
        collect(True)
        prev = steps[-1] if steps else None
        if prev and prev["line"] == line and prev["fn"] == fn and prev["events_total"] == result.get("events_total", 0) \
                and len(prev["heap"]) == len(result["heap"]):
            steps.pop()
        steps.append({"line": line, "fn": fn, "frames": result["frames"], "globals": result["globals"],
                      "heap": result["heap"], "freed": result["freed"], "events": result["events"],
                      "events_total": result.get("events_total", 0), "output": read_output()})
        thread().StepInto()
        note_stop()
        guard = 0
        while is_alive() and guard < 400 and stop["reason"] != "signal" and not at_line_start():
            guard += 1
            ln, fn2, newest = user_line()
            if ln and newest:
                thread().StepInto()
            elif ln:
                thread().StepOut()
            else:
                process.Continue() if guard > 50 else thread().StepOut()
            note_stop()
        if stop["reason"] == "signal":
            break
    final = {"line": 0, "fn": "", "end": True, "output": read_output()}
    if stop["reason"] == "signal" and is_alive():
        line, fn, _ = user_line()
        for k in ("frames", "globals", "heap", "freed", "events"):
            result[k] = []
        collect(True)
        final.update({"line": line, "fn": fn, "crash": stop.get("signal"), "frames": result["frames"],
                      "globals": result["globals"], "heap": result["heap"], "freed": result["freed"],
                      "events": result["events"], "events_total": result.get("events_total", 0)})
    elif not truncated:
        for k in ("frames", "globals", "heap", "freed", "events"):
            result[k] = []
        stop["reason"] = "exited"
        collect(False)
        final.update({"heap": result["heap"], "events": result["events"],
                      "events_total": result.get("events_total", 0)})
    if not truncated:
        steps.append(final)
    out = {"timeline": steps, "truncated": truncated, "classes": classes()}
    with open(OUT, "w") as fh:
        json.dump(out, fh)


def __lldb_init_module(debugger, internal_dict):
    try:
        run(debugger)
    except Exception as e:  # noqa: BLE001
        try:
            with open(OUT, "w") as fh:
                json.dump({"failed": "lldb: " + short(e, 120)}, fh)
        except OSError:
            pass
    finally:
        try:
            if process and process.IsValid():
                process.Kill()
        except Exception:
            pass
