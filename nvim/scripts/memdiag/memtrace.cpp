// Linked into the study-mode memory diagram's build of your program (never your real build).
// Logs every heap allocation/free and every call into your own functions (constructors,
// destructors, methods) to the file named by $MEMDIAG_LOG, so the gdb script can show
// what's on the heap and the order things happened in.
//
// Lines:  N <addr> <size> <caller> <caller's caller>   operator new / new[]
//         D <addr> <caller> <caller's caller>          operator delete / delete[]
//   (the caller's caller is there because `delete p` on a class with a virtual destructor
//   calls operator delete from inside the destructor, not from your line)
//         E <fn> <callsite>          entered one of your functions
//         X <fn>                     left it
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <new>
#include <unistd.h>

#define NOI __attribute__((no_instrument_function))

static int log_fd = -2;
static long events = 0;
static const long MAX_EVENTS = 20000; // stop logging calls in long loops (heap is always logged)

NOI static void out(const char *s, int n) {
  if (log_fd == -2) {
    const char *path = getenv("MEMDIAG_LOG");
    log_fd = path ? open(path, O_WRONLY | O_CREAT | O_TRUNC, 0600) : -1;
  }
  if (log_fd >= 0) { ssize_t r = write(log_fd, s, n); (void)r; }
}

NOI static void line(char kind, const void *a, const void *b, size_t n, bool has_n, const void *c = nullptr) {
  char buf[128];
  int len = has_n ? snprintf(buf, sizeof buf, "%c %p %zu %p %p\n", kind, a, n, b, c)
                  : snprintf(buf, sizeof buf, "%c %p %p %p\n", kind, a, b, c);
  out(buf, len);
}

// The return address one frame further up, by following frame pointers (your code is built
// with them). Gives up rather than guess when the chain doesn't look like a stack.
NOI static void *caller2(void **fp) {
  if (!fp) return nullptr;
  void **up = (void **)fp[0];
  if (!up || up <= fp || (char *)up - (char *)fp > (1 << 20)) return nullptr;
  return up[1];
}

NOI static void *alloc(size_t n, void *caller, void *c2) {
  void *p = malloc(n ? n : 1);
  if (!p) throw std::bad_alloc();
  line('N', p, caller, n, true, c2);
  return p;
}

NOI static void release(void *p, void *caller, void *c2) {
  if (!p) return;
  line('D', p, caller, 0, false, c2);
  free(p);
}

#define CALLER __builtin_return_address(0), caller2((void **)__builtin_frame_address(0))
NOI void *operator new(size_t n) { return alloc(n, CALLER); }
NOI void *operator new[](size_t n) { return alloc(n, CALLER); }
NOI void *operator new(size_t n, const std::nothrow_t &) noexcept {
  try { return alloc(n, CALLER); } catch (...) { return nullptr; }
}
NOI void *operator new[](size_t n, const std::nothrow_t &) noexcept {
  try { return alloc(n, CALLER); } catch (...) { return nullptr; }
}
NOI void operator delete(void *p) noexcept { release(p, CALLER); }
NOI void operator delete[](void *p) noexcept { release(p, CALLER); }
NOI void operator delete(void *p, size_t) noexcept { release(p, CALLER); }
NOI void operator delete[](void *p, size_t) noexcept { release(p, CALLER); }
NOI void operator delete(void *p, const std::nothrow_t &) noexcept { release(p, CALLER); }
NOI void operator delete[](void *p, const std::nothrow_t &) noexcept { release(p, CALLER); }

extern "C" {
NOI void __cyg_profile_func_enter(void *fn, void *site) {
  if (++events > MAX_EVENTS) return;
  line('E', fn, site, 0, false);
}
NOI void __cyg_profile_func_exit(void *fn, void *site) {
  if (events > MAX_EVENTS) return;
  line('X', fn, site, 0, false);
}
}

// Unbuffered output, so everything printed so far is in the file when gdb pauses the program.
NOI __attribute__((constructor)) static void unbuffered() { setvbuf(stdout, nullptr, _IONBF, 0); }
