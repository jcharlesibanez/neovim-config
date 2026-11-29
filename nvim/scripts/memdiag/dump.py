# Run inside gdb by the study-mode memory diagram (lua/dreamcore/memdiag.lua).
# Runs your program to a line, then writes a JSON snapshot of memory: the call stack and
# every variable in it, the heap blocks (typed by whatever points at them), your classes
# (layout, bases, vtables), globals, the constructor/destructor/new/delete trace, and output.
#
# Environment: MEMDIAG_SRC (source file), MEMDIAG_LINE (stop line, 0 = end of main),
# MEMDIAG_AFTER (0 = stop before the line, 1 = after it runs, 2 = at the end of the function
# the line is in, just before it returns), MEMDIAG_LOG (memtrace log), MEMDIAG_OUT (JSON),
# MEMDIAG_STDOUT (program output file).
# MEMDIAG_TIMELINE=1: instead of one snapshot, step through your code from the start of main
# (into your functions, constructors and destructors; over the library) and write one
# snapshot per step: {"timeline": [...], "classes": [...]} — the panel's ←/→ playback.
import json
import os
import re
import resource
import time

import gdb

SRC = os.environ["MEMDIAG_SRC"]
LINE = int(os.environ.get("MEMDIAG_LINE", "0") or 0)
MODE = os.environ.get("MEMDIAG_AFTER", "0")
AFTER, AT_END = MODE == "1", MODE == "2"
LOG = os.environ["MEMDIAG_LOG"]
OUT = os.environ["MEMDIAG_OUT"]
STDOUT = os.environ["MEMDIAG_STDOUT"]

MAX_DEPTH = 6
MAX_ELEMS = 8
MAX_NODES = 600
MAX_EVENTS = 80

for cmd in ("set pagination off", "set confirm off", "set print object on",
            "set print static-members off", "set print pretty off",
            "set print elements 40", "set print repeats 1000", "set width 0",
            "set print frame-arguments none", "set step-mode off"):
    gdb.execute(cmd, to_string=True)

# The program inherits these from gdb: an infinite loop is stopped after a few seconds of
# CPU, and a runaway `new` loop or print loop can't eat the machine.
try:
    # (gdb itself is under this limit too: stepping a whole run takes longer, so a recording
    # gets more; it also stops itself after MEMDIAG_MAXSTEPS steps or 20 seconds)
    cpu = 30 if os.environ.get("MEMDIAG_TIMELINE") == "1" else 5
    resource.setrlimit(resource.RLIMIT_CPU, (cpu, cpu + 1))
    resource.setrlimit(resource.RLIMIT_AS, (4 << 30, 4 << 30))
    resource.setrlimit(resource.RLIMIT_FSIZE, (32 << 20, 32 << 20))
except Exception:
    pass

result = {"stop": {}, "frames": [], "globals": [], "heap": [], "classes": [],
          "events": [], "output": "", "notes": []}


def is_user_symtab(symtab):
    if symtab is None:
        return False
    try:
        return symtab.fullname() == SRC or symtab.filename == SRC
    except Exception:
        return symtab.filename == SRC


PRETTY = [
    (re.compile(r"std::__cxx11::basic_string<char, std::char_traits<char>, std::allocator<char> ?>"), "std::string"),
    (re.compile(r"std::basic_string<char, std::char_traits<char>, std::allocator<char> ?>"), "std::string"),
    (re.compile(r"std::__cxx11::"), "std::"),
    (re.compile(r", std::allocator<[^<>]*(<[^<>]*>)?[^<>]*> ?>"), ">"),
    (re.compile(r", std::default_delete<[^<>]*(<[^<>]*>)?[^<>]*> ?>"), ">"),
]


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
        block = gdb.block_for_pc(pc)
        while block is not None and block.function is None:
            block = block.superblock
        if block is not None:
            name = block.function.print_name
            user = is_user_symtab(block.function.symtab)
        sal = gdb.find_pc_line(pc)
        if sal and sal.symtab is not None:
            line = sal.line
    except Exception:
        pass
    if name is None:
        try:
            info = gdb.execute("info symbol %d" % pc, to_string=True)
            m = re.match(r"(.+?)( \+ \d+)? in section", info)
            if m:
                name = m.group(1)
        except Exception:
            pass
    _fn_cache[pc] = (pretty(name) if name else None, line, user)
    return _fn_cache[pc]


def vtable_owner(ptr):
    """'Dog' for a vptr that points into `vtable for Dog`."""
    try:
        info = gdb.execute("info symbol %d" % ptr, to_string=True)
        m = re.match(r"vtable for (.+?)( \+ \d+)? in section", info)
        if m:
            return m.group(1)
    except Exception:
        pass
    return None


# ---------------------------------------------------------------- values
LIB_PREFIXES = ("std::", "__gnu_cxx::", "__cxx11::")
refs = []            # (address, gdb.Type of what's there, label of who points)
lib_buffers = {}     # heap address -> owner description (vector/string buffers)
node_count = 0


def is_lib_type(t):
    name = t.name or t.tag or ""
    return name.startswith(LIB_PREFIXES)


def int_of(v):
    try:
        return int(v.cast(gdb.lookup_type("unsigned long")))
    except Exception:
        try:
            return int(v)
        except Exception:
            return 0


def note_lib_buffer(val, st, owner):
    """Remember which heap buffer belongs to a std::vector / std::string, and return the
    user-typed elements of a vector so they can be drawn."""
    name = st.name or ""
    try:
        if name.startswith("std::vector<"):
            impl = val["_M_impl"]
            start, finish = int_of(impl["_M_start"]), int_of(impl["_M_finish"])
            cap = int_of(impl["_M_end_of_storage"])
            if start:
                lib_buffers[start] = "buffer of %s" % owner
            elem = st.template_argument(0)
            return start, finish, cap, elem
        if name.startswith("std::__cxx11::basic_string<") or name.startswith("std::basic_string<"):
            p = int_of(val["_M_dataplus"]["_M_p"])
            if p and p != int_of(val.address):
                lib_buffers[p] = "characters of %s" % owner
    except Exception:
        pass
    return None


SMART_RE = re.compile(r"get\(\) = (0x[0-9a-f]+)")


def node(name, val, depth, owner, offset=None):
    global node_count
    node_count += 1
    t = val.type
    st = t.strip_typedefs()
    n = {"name": name, "type": pretty(t), "size": st.sizeof if st.code != gdb.TYPE_CODE_FUNC else 0}
    if offset is not None:
        n["off"] = offset
    try:
        if val.address is not None:
            n["addr"] = int_of(val.address)
    except Exception:
        pass
    if node_count > MAX_NODES:
        n["kind"], n["value"] = "more", "…"
        return n
    code = st.code
    try:
        if code in (gdb.TYPE_CODE_REF, getattr(gdb, "TYPE_CODE_RVALUE_REF", -1)):
            target = val.referenced_value()
            n["kind"] = "ref"
            n["target"] = int_of(target.address)
            tt = target.type.strip_typedefs()
            if tt.code in (gdb.TYPE_CODE_STRUCT, gdb.TYPE_CODE_UNION) and not is_lib_type(tt):
                n["value"] = pretty(target.dynamic_type)
            else:
                n["value"] = short(target)
        elif code == gdb.TYPE_CODE_PTR:
            p = int_of(val)
            n["kind"] = "ptr"
            n["ptr"] = p
            target = st.target().strip_typedefs()
            if p == 0:
                n["value"] = "nullptr"
            elif target.code == gdb.TYPE_CODE_FUNC:
                n["value"] = "→ " + (fn_at(p)[0] or hex(p))
            elif target.code == gdb.TYPE_CODE_INT and target.sizeof == 1:
                try:
                    n["value"] = '"%s"' % short(val.string(length=40), 40)
                except Exception:
                    n["value"] = hex(p)
                refs.append((p, target, owner))
            else:
                pointee = target
                if target.code == gdb.TYPE_CODE_STRUCT:
                    try:
                        pointee = val.dynamic_type.strip_typedefs().target()
                    except Exception:
                        pass
                    if str(pointee) != str(target):
                        n["dyn"] = pretty(pointee)
                refs.append((p, pointee, owner))
        elif code in (gdb.TYPE_CODE_STRUCT, gdb.TYPE_CODE_UNION):
            if is_lib_type(st):
                n["kind"] = "lib"
                text = str(val)
                n["value"] = short(pretty(text), 70)
                m = SMART_RE.search(text)
                if m and ("unique_ptr" in (st.name or "") or "shared_ptr" in (st.name or "")):
                    p = int(m.group(1), 16)
                    n["kind"], n["ptr"] = "ptr", p
                    n["smart"] = (st.name or "").split("<")[0]
                    try:
                        pointee = st.template_argument(0).strip_typedefs()
                        n["pointee"] = pretty(pointee)
                        if p:
                            refs.append((p, pointee, owner))
                    except Exception:
                        pass
                    if "use count" in text:
                        mm = re.search(r"use count (\d+)", text)
                        if mm:
                            n["count"] = int(mm.group(1))
                vec = note_lib_buffer(val, st, owner)
                if vec and depth < MAX_DEPTH:
                    start, finish, cap, elem = vec
                    es = elem.strip_typedefs()
                    count = (finish - start) // max(1, es.sizeof)
                    n["len"], n["cap"] = count, (cap - start) // max(1, es.sizeof)
                    if es.code in (gdb.TYPE_CODE_STRUCT, gdb.TYPE_CODE_PTR) and not is_lib_type(es):
                        kids = []
                        base = gdb.Value(start).cast(es.pointer())
                        for i in range(min(count, MAX_ELEMS)):
                            kids.append(node("[%d]" % i, (base + i).dereference(), depth + 1, owner))
                        n["children"] = kids
                        n["heapkids"] = True
            else:
                n["kind"] = "obj"
                dyn = None
                try:
                    dyn = val.dynamic_type
                    if str(dyn.strip_typedefs()) != str(st):
                        n["dyn"] = pretty(dyn)
                except Exception:
                    pass
                if depth >= MAX_DEPTH:
                    n["value"] = "{…}"
                    return n
                kids = []
                for f in st.fields():
                    if not hasattr(f, "bitpos"):
                        continue  # static member
                    off = f.bitpos // 8
                    if f.is_base_class:
                        k = node(f.name, val.cast(f.type), depth + 1, owner, off)
                        k["kind"] = "base"
                        kids.append(k)
                    elif f.name and f.name.startswith("_vptr"):
                        vp = int_of(val[f])
                        kids.append({"name": "vptr", "kind": "vptr", "off": off, "size": 8,
                                     "type": "vtable*", "value": vtable_owner(vp)})
                    else:
                        kids.append(node(f.name or "?", val[f], depth + 1, owner, off))
                n["children"] = kids
        elif code == gdb.TYPE_CODE_ARRAY:
            n["kind"] = "array"
            lo, hi = st.range()
            et = st.target().strip_typedefs()
            if et.code == gdb.TYPE_CODE_INT and et.sizeof == 1:
                n["value"] = short(val, 50)
            else:
                kids = []
                for i in range(lo, min(hi, lo + MAX_ELEMS - 1) + 1):
                    kids.append(node("[%d]" % i, val[i], depth + 1, owner, (i - lo) * et.sizeof))
                if hi - lo + 1 > MAX_ELEMS:
                    kids.append({"name": "…", "kind": "more", "value": "%d more" % (hi - lo + 1 - MAX_ELEMS)})
                n["children"] = kids
        else:
            n["kind"] = "val"
            n["value"] = short(val, 50)
    except gdb.MemoryError:
        n["kind"], n["value"] = "bad", "<can't read memory>"
    except Exception as e:  # noqa: BLE001
        n.setdefault("kind", "val")
        n["value"] = "<%s>" % short(e, 40)
    return n


# ---------------------------------------------------------------- classes
def user_symtab():
    try:
        return gdb.lookup_global_symbol("main").symtab
    except Exception:
        return None


def user_types():
    seen, out = set(), []
    symtab = user_symtab()
    if symtab is None:
        return out
    for block in (symtab.global_block(), symtab.static_block()):
        for sym in block:
            if sym.addr_class != gdb.SYMBOL_LOC_TYPEDEF or not is_user_symtab(sym.symtab):
                continue
            t = sym.type.strip_typedefs()
            if t.code not in (gdb.TYPE_CODE_STRUCT, gdb.TYPE_CODE_UNION):
                continue
            key = str(t)
            if key in seen or key.startswith(LIB_PREFIXES) or "<lambda" in key or key.startswith("{"):
                continue
            seen.add(key)
            out.append((sym.line, t))
    out.sort(key=lambda x: x[0])
    return out


VT_COUNTS = {}
try:
    with open(os.environ.get("MEMDIAG_CLASSDUMP", "")) as fh:
        for m in re.finditer(r"^Vtable for (.+)\n.*?: (\d+) entries", fh.read(), re.M):
            VT_COUNTS[m.group(1).strip()] = int(m.group(2))
except OSError:
    pass


def vtable_entries(cls):
    try:
        vt = gdb.parse_and_eval("&'vtable for %s'" % cls)
    except Exception:
        return None
    base = int_of(vt) + 16  # skip offset-to-top and typeinfo
    vpp = gdb.lookup_type("unsigned long").pointer()
    want = VT_COUNTS.get(cls)
    slots = []
    for i in range((want - 2) if want else 64):
        try:
            p = int(gdb.Value(base + 8 * i).cast(vpp).dereference())
        except Exception:
            break
        if p == 0:
            slots.append(None)  # an abstract class's destructor slots are empty
            continue
        name = fn_at(p)[0]
        if not name or name.startswith(("vtable for", "typeinfo for", "VTT for")):
            break
        slots.append("= 0 (pure virtual)" if name.startswith("__cxa_pure_virtual") else name)
    if want is None:
        while slots and slots[-1] is None:
            slots.pop()  # no class dump: trailing zeros are the next vtable's header
    out = []
    for e in slots:
        e = "(abstract destructor)" if e is None else e
        if out and out[-1] == e and ("~" in e or e == "(abstract destructor)"):
            continue  # the two destructor slots (complete + deleting) -> one line
        out.append(e)
    return out


def class_info(line, t):
    name = str(t)
    info = {"name": name, "line": line, "size": t.sizeof, "kind": "struct" if t.code == gdb.TYPE_CODE_STRUCT else "union",
            "bases": [], "fields": [], "methods": [], "vtable": None}
    access = {}
    try:
        text = gdb.execute("ptype %s" % (("'%s'" % name) if "<" in name else name), to_string=True)
        head = text.split("\n", 1)[0]
        if head.startswith("type = class"):
            info["kind"] = "class"
        m = re.search(r":\s*(.*?)\s*\{", head)
        base_access = {}
        if m:
            for part in re.split(r",\s*(?![^<]*>)", m.group(1)):
                bits = part.split()
                if bits:
                    base_access[" ".join(b for b in bits if b not in ("public", "private", "protected", "virtual"))] = \
                        " ".join(b for b in bits if b in ("public", "private", "protected", "virtual"))
        info["_base_access"] = base_access
        current = "private" if info["kind"] == "class" else "public"
        for raw in text.split("\n")[1:]:
            s = raw.strip()
            if s in ("public:", "private:", "protected:"):
                current = s[:-1]
                continue
            if not s or s == "}" or s.startswith("typedef"):
                continue
            if "(" in s:
                sig = s.rstrip(";")
                sig = pretty(re.sub(r"\(void\)", "()", sig))
                info["methods"].append({"sig": sig, "access": current, "virtual": sig.startswith("virtual")})
            else:
                fm = re.search(r"([A-Za-z_]\w*)(\[[^\]]*\])*;$", s)
                if fm:
                    access[fm.group(1)] = (current, s.startswith("static"))
                    if s.startswith("static"):
                        info["fields"].append({"name": fm.group(1), "type": s[7:].rsplit(" ", 1)[0], "static": True,
                                               "access": current})
    except Exception:
        info["_base_access"] = {}
    for f in t.fields():
        if not hasattr(f, "bitpos"):
            continue
        if f.is_base_class:
            info["bases"].append({"name": str(f.type), "off": f.bitpos // 8, "size": f.type.sizeof,
                                  "access": info["_base_access"].get(str(f.type), "")})
        elif f.name and f.name.startswith("_vptr"):
            info["fields"].append({"name": "vptr", "type": "vtable*", "off": f.bitpos // 8, "size": 8, "vptr": True})
        else:
            acc, _ = access.get(f.name, ("", False))
            info["fields"].append({"name": f.name, "type": pretty(f.type), "off": f.bitpos // 8,
                                   "size": f.type.sizeof, "access": acc})
    del info["_base_access"]
    vt = vtable_entries(name)
    if vt is not None:
        info["vtable"] = vt
    elif any(m["virtual"] for m in info["methods"]):
        info["vtable"] = []  # virtual, but the vtable isn't in the program (class never constructed)
    return info


# ---------------------------------------------------------------- run
stop = {"reason": None}


def on_stop(ev):
    if isinstance(ev, gdb.SignalEvent):
        stop["reason"], stop["signal"] = "signal", ev.stop_signal
    elif isinstance(ev, gdb.BreakpointEvent):
        stop["reason"] = "breakpoint"
        stop["bps"] = [b.number for b in ev.breakpoints]
    else:
        stop["reason"] = stop["reason"] or "stopped"


def on_exit(ev):
    stop["reason"] = "exited"
    stop["code"] = getattr(ev, "exit_code", None)


gdb.events.stop.connect(on_stop)
gdb.events.exited.connect(on_exit)


def main_end_line():
    try:
        sym = gdb.lookup_global_symbol("main")
        block = gdb.block_for_pc(int_of(sym.value().address))
        while block.function is None:
            block = block.superblock
        lines = [e.line for e in sym.symtab.linetable() if block.start <= e.pc < block.end and e.line]
        return max(lines) if lines else None
    except Exception:
        return None


def run_to_epilogue():
    """From a breakpoint inside a function, run on to its last instruction (before the
    stack frame is torn down), so every member and local is finished."""
    global where
    try:
        frame = gdb.selected_frame()
        block = frame.block()
        while block.function is None:
            block = block.superblock
        insns = frame.architecture().disassemble(block.start, block.end - 1)
        rets = [i for i, ins in enumerate(insns) if ins["asm"].strip().startswith("ret")]
        if not rets:
            return
        k = rets[-1]
        if k > 0 and insns[k - 1]["asm"].strip().startswith(("leave", "pop    %rbp", "pop %rbp")):
            k -= 1
        bp = gdb.Breakpoint("*%d" % insns[k]["addr"], internal=True, temporary=True)
        gdb.execute("continue", to_string=True)
        where = "fnend"
        del bp
    except Exception:
        pass


end_line = main_end_line()
# main's last line with code should be its closing brace (MEMDIAG_MAINEND, from the
# editor). If it isn't, main never gets there (an endless loop): don't pause mid-loop.
MAINEND = int(os.environ.get("MEMDIAG_MAINEND", "0") or 0)
if MAINEND and end_line != MAINEND:
    end_line = None
TIMELINE = os.environ.get("MEMDIAG_TIMELINE") == "1"
if TIMELINE:
    end_line, LINE = None, 0
    try:
        gdb.Breakpoint("main", internal=True, temporary=True)
    except Exception:
        pass
end_bp = None
cursor_bp = None
if end_line:
    end_bp = gdb.Breakpoint("%s:%d" % (SRC, end_line), internal=True)
if LINE and LINE != end_line:
    try:
        cursor_bp = gdb.Breakpoint("%s:%d" % (SRC, LINE), internal=True)
    except Exception:
        cursor_bp = None

for path in (LOG, STDOUT):
    try:
        os.remove(path)
    except OSError:
        pass

try:
    gdb.execute("run > %s 2>&1 < /dev/null" % STDOUT, to_string=True)
except gdb.error as e:
    result["notes"].append(short(e, 80))

where = "end"
if stop["reason"] == "breakpoint":
    hit = stop.get("bps", [])
    if cursor_bp is not None and cursor_bp.number in hit:
        where = "line"
        if AFTER:
            try:
                gdb.execute("next", to_string=True)
            except gdb.error:
                pass
        elif AT_END:
            run_to_epilogue()
    if end_bp is not None:
        end_bp.enabled = False

alive = gdb.selected_inferior().pid != 0
if not alive:
    stop["reason"] = "exited" if stop["reason"] != "signal" else "signal"

# ---------------------------------------------------------------- one snapshot
def collect(alive):
    """Fill result's frames, globals, heap, freed and events for where the program is now
    (or, when it has finished, what leaked)."""
    global node_count
    refs.clear()
    lib_buffers.clear()
    node_count = 0
    # ---------------------------------------------------------------- stack
    if alive:
        frame = gdb.newest_frame()
        first_user = True
        depth = 0
        while frame is not None and depth < 16:
            depth += 1
            fn = frame.function()
            sal = frame.find_sal()
            user = (fn is not None and is_user_symtab(fn.symtab) and sal is not None and is_user_symtab(sal.symtab)
                    and not fn.print_name.startswith(LIB_PREFIXES))
            if not user:
                if not result["frames"]:
                    # crashed or stopped inside the library: show where, then move up to your code
                    result["stop"]["inside"] = pretty(fn.print_name) if fn else (frame.name() or "??")
                frame = frame.older()
                continue
            fline = sal.line if sal else 0
            entry = {"fn": pretty(fn.print_name), "line": fline, "vars": []}
            seen = set()
            block = None
            try:
                block = frame.block()
            except RuntimeError:
                pass
            syms = []
            while block is not None:
                for sym in block:
                    if not (sym.is_variable or sym.is_argument) or sym.name in seen:
                        continue
                    if not sym.is_argument and sym.addr_class != gdb.SYMBOL_LOC_STATIC:
                        if first_user and sym.line >= fline and stop["reason"] != "signal" and where != "fnend":
                            continue  # declared on or after the paused line: not made yet
                        if not first_user and sym.line > fline:
                            continue
                    seen.add(sym.name)
                    syms.append(sym)
                if block.function is not None:
                    break
                block = block.superblock
            syms.sort(key=lambda s: (0 if s.is_argument else 1, s.line))
            for sym in syms:
                try:
                    v = sym.value(frame)
                except Exception:
                    continue
                label = "%s in %s()" % (sym.name, fn.print_name.split("(")[0])
                n = node(sym.name, v, 0, label)
                if sym.is_argument:
                    n["arg"] = True
                    if sym.name == "this" and n.get("ptr"):
                        try:
                            obj = v.cast(v.dynamic_type).dereference()
                            n["children"] = node("*this", obj, 1, "this")["children"]
                        except Exception:
                            pass
                if sym.addr_class == gdb.SYMBOL_LOC_STATIC:
                    n["static"] = True
                if not first_user and sym.line == fline and not sym.is_argument:
                    n["building"] = True
                entry["vars"].append(n)
            result["frames"].append(entry)
            first_user = False
            frame = frame.older()
            if fn.print_name == "main" or fn.print_name.startswith("main("):
                break

        if stop["reason"] == "signal" and result["frames"]:
            result["stop"]["line"] = result["frames"][0]["line"]

        # ------------------------------------------------------------ globals
        try:
            symtab = user_symtab()
            if symtab is not None:
                for block in (symtab.global_block(), symtab.static_block()):
                    for sym in block:
                        if sym.is_variable and is_user_symtab(sym.symtab) and sym.line > 0:
                            try:
                                result["globals"].append(node(sym.name, sym.value(), 0, "global " + sym.name))
                            except Exception:
                                pass
                result["globals"].sort(key=lambda n: n["name"])
        except Exception:
            pass

    # ---------------------------------------------------------------- trace log & heap
    blocks = {}       # live: addr -> dict
    freed = {}        # addr -> line deleted at
    events = []
    hid = 0
    calls = []        # stack of [function name, shown in the trace?]


    def call_depth():
        return sum(1 for c in calls if c[1])


    def hexarg(parts, i):
        try:
            return int(parts[i], 16) if len(parts) > i else 0
        except ValueError:
            return 0  # "(nil)"


    def site(caller, c2):
        """(line, is_user) for where new/delete was written. When the immediate caller is a
        destructor or library code (std::make_unique), use the frame above it."""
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
                # `delete p` runs the "deleting destructor", which calls the real one: show it once
                show = bool(name) and not (calls and calls[-1][0] == name and "::~" in name)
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
                # made inside the library for one of your types (std::make_unique / make_shared)
                ts = t.strip_typedefs()
                if ts.code != gdb.TYPE_CODE_STRUCT or is_lib_type(ts):
                    continue
                hid += 1
                b["user"], b["id"] = True, "H%d" % hid
                b["via"] = (b.get("in") or "").split("<")[0]
                if b.get("line"):
                    b["via"] += " on line %d" % b["line"]
            typed.add(b["addr"])
            try:
                es = t.strip_typedefs()
                esize = max(1, es.sizeof)
                count = (b["addr"] + b["size"] - p) // esize
                b["type"] = pretty(es)
                if p != b["addr"]:
                    b["cookie"] = p - b["addr"]
                label = "*%s" % b["id"]
                base = gdb.Value(p).cast(es.pointer())
                if count > 1:
                    b["count"] = count
                    b["items"] = [node("[%d]" % j, (base + j).dereference(), 1, "%s[%d]" % (b["id"], j))
                                  for j in range(min(count, MAX_ELEMS))]
                else:
                    b["obj"] = node(b["id"], base.dereference(), 1, label)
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
        # The program finished before the pause point: whatever was never deleted leaked.
        result["heap"] = [b for b in blocks.values() if b["user"]]
        result["leaked_at_exit"] = True



def user_line():
    """(line, function) of the innermost frame in your code, and whether it's the newest frame."""
    try:
        f = gdb.newest_frame()
        newest = True
        while f is not None:
            fn, sal = f.function(), f.find_sal()
            if (fn is not None and sal is not None and sal.symtab is not None and is_user_symtab(sal.symtab)
                    and not fn.print_name.startswith(LIB_PREFIXES)):
                return sal.line, pretty(fn.print_name), newest
            f = f.older()
            newest = False
    except Exception:
        pass
    return 0, "", False


def read_output():
    try:
        with open(STDOUT, errors="replace") as fh:
            return fh.read(4000)
    except OSError:
        return ""


def is_alive():
    return gdb.selected_inferior().pid != 0


if not TIMELINE:
    collect(alive)
else:
    # Step through your code: into your functions (constructors and destructors included),
    # over everything in the library. One snapshot per step.
    # (gdb's `skip` would be neater, but with -finstrument-functions it stops `step` from
    # entering constructors, so library frames are left with `finish` instead)
    try:
        gdb.execute("set debuginfod enabled off", to_string=True)
    except gdb.error:
        pass

    def at_line_start():
        """In your code, newest frame, at the first instruction of a line."""
        try:
            f = gdb.newest_frame()
            fn, sal = f.function(), f.find_sal()
            return (fn is not None and sal is not None and sal.symtab is not None and is_user_symtab(sal.symtab)
                    and not fn.print_name.startswith(LIB_PREFIXES) and sal.pc == f.pc())
        except Exception:
            return False
    MAX_STEPS = int(os.environ.get("MEMDIAG_MAXSTEPS", "300") or 300)
    t0 = time.time()
    steps = []
    truncated = False
    where = "line"
    while is_alive():
        if len(steps) >= MAX_STEPS or time.time() - t0 > 20:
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
            steps.pop()  # same spot twice (a destructor's two entry points): keep the later one
        steps.append({"line": line, "fn": fn, "frames": result["frames"], "globals": result["globals"],
                      "heap": result["heap"], "freed": result["freed"], "events": result["events"],
                      "events_total": result.get("events_total", 0), "output": read_output()})
        try:
            gdb.execute("step", to_string=True)
        except gdb.error:
            pass
        # Keep going until the start of a line in your code: out of library code with
        # `finish`, through the rest of a half-done line with `step`.
        guard = 0
        while is_alive() and guard < 400 and stop["reason"] != "signal" and not at_line_start():
            guard += 1
            line, fn, newest = user_line()
            try:
                gdb.execute("step" if (line and newest) else ("finish" if line else "step"), to_string=True)
            except gdb.error:
                break
        if stop["reason"] == "signal":
            break
    final = {"line": 0, "fn": "", "end": True, "output": read_output()}
    if stop["reason"] == "signal" and is_alive():
        # crashed: one last snapshot of where and how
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
    out = {"timeline": steps, "truncated": truncated, "classes": []}
    try:
        out["classes"] = [class_info(line, t) for line, t in user_types()]
    except Exception:
        pass
    with open(OUT, "w") as fh:
        json.dump(out, fh)
    try:
        gdb.execute("kill", to_string=True)
    except Exception:
        pass
    gdb.execute("quit", to_string=True)

# ---------------------------------------------------------------- classes & output
try:
    result["classes"] = [class_info(line, t) for line, t in user_types()]
except Exception as e:  # noqa: BLE001
    result["notes"].append("classes: " + short(e, 60))

try:
    with open(STDOUT, errors="replace") as fh:
        result["output"] = fh.read(4000)
except OSError:
    pass

result["stop"].update({"reason": stop["reason"], "where": where, "signal": stop.get("signal"),
                       "code": stop.get("code"), "end_line": end_line})
if alive and result["frames"]:
    result["stop"].setdefault("line", result["frames"][0]["line"])

with open(OUT, "w") as fh:
    json.dump(result, fh)

try:
    gdb.execute("kill", to_string=True)
except Exception:
    pass
gdb.execute("quit", to_string=True)
