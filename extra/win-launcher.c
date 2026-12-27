/*
 * Alias launcher for the windows-hosted clang distribution.
 *
 * The Windows zip uses regular files for bin/<triple>-<tool>.exe so users
 * can extract it without symlink support. A full copy of the tool per
 * alias multiplies the 100 MB+ driver by the number of aliases (over 500 for
 * the 26 targets) and makes the zip several GB; every alias is a copy of this
 * small program instead, the arrangement llvm-mingw ships with its
 * wrappers/clang-target-wrapper.c and wrappers/native-wrapper.h.
 *
 * The alias name carries the tool and, for <triple>-<tool> names, the
 * triple. Compiler driver modes start the real driver in ../clang/bin with
 * --target=<triple> prepended; the driver then loads its implicit
 * <triple>-<mode>.cfg next to itself and resolves the resource dir,
 * runtimes and lld from clang/bin exactly like on unix hosts. The other
 * aliases (ld, ar and the unprefixed lld-link, ...) start their llvm tool
 * with the rest of the command line forwarded verbatim, so argument quoting
 * is never reinterpreted.
 *
 * windres and dlltool pick their target from their own program name, which
 * the hand-over would hide (llvm-mingw therefore ships these two as real
 * copies). The launcher tells them instead: windres takes the triple as
 * --target=<triple>, dlltool takes the machine as -m<emulation>. Without the
 * prefix the tools fall back to the host default, so the argument is
 * essential, and a later --target or -m from the user still wins.
 *
 * ld.lld links ELF unless its first arguments name a COFF emulation, so the
 * ld alias of the mingw targets gives it "-m <emulation>" (llvm-mingw's
 * wrappers/ld-wrapper.sh). On unix hosts, where the aliases are symlinks,
 * that alias is extra/ld-wrapper.sh instead.
 *
 * The alias parsing is shared with a unix build of this file, which execs
 * the real tool instead of spawning it. Use that build to exercise the
 * aliases on a unix host: compile it and copy it over the symlinks of a
 * dist's bin/.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* the real tools, relative to the directory of the alias, separator included */
#ifdef _WIN32
#define TOOL_DIR L"..\\clang\\bin\\"
#else
#define TOOL_DIR "../clang/bin/"
#endif

/* what a prefixed alias tells its tool about the target */
enum target {
	T_NONE,    /* nothing: the tool is target-agnostic */
	T_TRIPLE,  /* --target=<triple>, the compiler driver modes */
	T_RC,      /* --target=<triple>, but only for the architectures llvm-rc handles */
	T_MACHINE, /* -m<emulation>, llvm-dlltool */
	T_COFF_LD  /* -m <emulation>, ld.lld for the mingw targets */
};

/* Aliases that do not map to llvm-<alias>. */
static const struct mode {
	const char *alias;
	const char *tool;
	enum target target;
} modes[] = {
	{ "clang", "clang", T_TRIPLE },
	{ "gcc", "clang", T_TRIPLE },
	{ "cc", "clang", T_TRIPLE },
	{ "clang++", "clang++", T_TRIPLE },
	{ "g++", "clang++", T_TRIPLE },
	{ "c++", "clang++", T_TRIPLE },
	{ "clang-cpp", "clang-cpp", T_TRIPLE },
	{ "cpp", "clang-cpp", T_TRIPLE },
	/* it reads the target from the compilation database it is given */
	{ "clang-scan-deps", "clang-scan-deps", T_NONE },
	{ "ld", "ld.lld", T_COFF_LD },
	{ "windres", "llvm-windres", T_RC },
	{ "dlltool", "llvm-dlltool", T_MACHINE },
	{ NULL, NULL, T_NONE }
};

/* the first component of a triple, as far as the tools below care */
enum arch {
	A_OTHER,
	A_X86,
	A_X86_64,
	A_ARM,
	A_AARCH64,
	A_MIPSEL
};

static enum arch arch_of(const char *triple, size_t len)
{
	const char *dash = memchr(triple, '-', len);
	size_t n = dash ? (size_t)(dash - triple) : len;

	if (n == 6 && !memcmp(triple, "x86_64", 6))
		return A_X86_64;
	if (n == 7 && !memcmp(triple, "aarch64", 7))
		return A_AARCH64;
	if (n == 6 && !memcmp(triple, "mipsel", 6))
		return A_MIPSEL;
	if (n == 4 && triple[0] == 'i' && triple[1] >= '3' && triple[1] <= '9' &&
	    !memcmp(triple + 2, "86", 2))
		return A_X86;
	if (n >= 3 && !memcmp(triple, "arm", 3) &&
	    (n == 3 || (n == 5 && triple[3] == 'v' && triple[4] >= '1' && triple[4] <= '9')))
		return A_ARM;
	return A_OTHER;
}

/* Whether a triple names a target of Windows: the mingw ones, which link COFF */
static int is_mingw(const char *triple, size_t len)
{
	for (size_t i = 0; i + 6 <= len; i++)
		if (!memcmp(triple + i, "-mingw", 6))
			return 1;
	return 0;
}

struct alias {
	char tool[64]; /* executable to start in TOOL_DIR */
	char arg[96];  /* what to tell it about the target, empty for nothing */
};

static int fail(const char *msg, const char *detail)
{
	fprintf(stderr, "launcher: %s%s%s\n", msg, detail ? ": " : "", detail ? detail : "");
	return 1;
}

/* Split an alias name into the tool to start and what to tell it about the
 * target. A triple contains a dash, so the unprefixed names in bin/ (ld.lld,
 * lld-link, llvm-ar) are started under their own name, and a tool whose name
 * has a dash of its own is split ahead of that dash. */
static int alias_resolve(const char *name, struct alias *alias)
{
	const char *dash = strrchr(name, '-');
	const char *tool;
	size_t triple_len;
	int written;
	size_t len = strlen(name);
	/* the names with a dash of their own, at the end of an alias */
	static const char *const compound[] = { "-clang-cpp", "-clang-scan-deps",
	                                        NULL };
	static const char *const emulation[] = {
		[A_OTHER] = NULL, [A_X86] = "i386", [A_X86_64] = "i386:x86-64",
		[A_ARM] = "arm", [A_AARCH64] = "arm64", [A_MIPSEL] = "r4000"
	};
	static const char *const ld_emulation[] = {
		[A_OTHER] = NULL, [A_X86] = "i386pe", [A_X86_64] = "i386pep",
		[A_ARM] = "thumb2pe", [A_AARCH64] = "arm64pe", [A_MIPSEL] = NULL
	};

	for (const char *const *c = compound; *c; c++) {
		size_t n = strlen(*c);

		if (len >= n && !strcmp(name + len - n, *c)) {
			dash = name + len - n;
			break;
		}
	}
	if (!dash || !memchr(name, '-', (size_t)(dash - name)))
		dash = NULL;
	tool = dash ? dash + 1 : name;
	triple_len = dash ? (size_t)(dash - name) : 0;
	if (triple_len > sizeof(alias->arg) - sizeof("--target="))
		return fail("target name too long", name);

	alias->arg[0] = '\0';
	for (const struct mode *m = modes; m->alias; m++) {
		if (strcmp(tool, m->alias))
			continue;
		enum arch arch = arch_of(name, triple_len);
		strcpy(alias->tool, m->tool);
		switch (m->target) {
		case T_TRIPLE:
			if (triple_len)
				snprintf(alias->arg, sizeof(alias->arg), "--target=%.*s", (int)triple_len, name);
			break;
		case T_RC:
			/* llvm-rc falls back to the host for other architectures */
			if (arch == A_X86 || arch == A_X86_64 || arch == A_ARM || arch == A_AARCH64)
				snprintf(alias->arg, sizeof(alias->arg), "--target=%.*s", (int)triple_len, name);
			break;
		case T_MACHINE:
			if (emulation[arch])
				snprintf(alias->arg, sizeof(alias->arg), "-m%s", emulation[arch]);
			break;
		case T_COFF_LD:
			/* a space: lld takes the emulation as the argument after -m */
			if (is_mingw(name, triple_len) && ld_emulation[arch])
				snprintf(alias->arg, sizeof(alias->arg), "-m %s", ld_emulation[arch]);
			break;
		case T_NONE:
			break;
		}
		return 0;
	}
	/* ar, nm, strip, ... */
	written = snprintf(alias->tool, sizeof(alias->tool), "%s%s", dash ? "llvm-" : "", tool);
	if (written < 0 || (size_t)written >= sizeof(alias->tool))
		return fail("tool name too long", name);
	return 0;
}

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <wchar.h>
#include <windows.h>

static wchar_t *wide(const char *s, size_t len)
{
	int n = MultiByteToWideChar(CP_UTF8, 0, s, (int)len, NULL, 0);
	wchar_t *w = malloc(((size_t)n + 1) * sizeof(*w));

	if (w) {
		MultiByteToWideChar(CP_UTF8, 0, s, (int)len, w, n);
		w[n] = 0;
	}
	return w;
}

static char *utf8(const wchar_t *ws, size_t len)
{
	int n = WideCharToMultiByte(CP_UTF8, 0, ws, (int)len, NULL, 0, NULL, NULL);
	char *s = malloc((size_t)n + 1);

	if (s) {
		WideCharToMultiByte(CP_UTF8, 0, ws, (int)len, s, n, NULL, NULL);
		s[n] = 0;
	}
	return s;
}

/* Only parse argv[0]. Quotes may surround all or part of the program name. */
static const wchar_t *command_tail(void)
{
	const wchar_t *p = GetCommandLineW();

	int quoted = 0;

	while (*p == L' ' || *p == L'\t')
		p++;
	for (; *p; p++) {
		if (*p == L'"')
			quoted = !quoted;
		else if (!quoted && (*p == L' ' || *p == L'\t'))
			break;
	}
	while (*p == L' ' || *p == L'\t')
		p++;
	return p;
}

/* plain main: the arguments come from GetCommandLineW(), so the unicode
 * startup object is not needed */
int main(void)
{
	static wchar_t self[4096], longname[4096];
	const size_t cap = sizeof(self) / sizeof(self[0]);
	struct alias alias;
	const wchar_t *path, *base, *tail;
	wchar_t *tool, *arg, *real, *cmd, *slash;
	char *name;
	size_t dirlen, len, real_len;
	DWORD n, code;
	STARTUPINFOW si;
	PROCESS_INFORMATION pi;

	n = GetModuleFileNameW(NULL, self, cap);
	if (n == 0 || n >= cap)
		return fail("cannot resolve its own path", NULL);
	/* CMake and Ninja start tools through their 8.3 short names when the
	 * path has spaces; only the long name carries the alias */
	n = GetLongPathNameW(self, longname, cap);
	path = n > 0 && n < cap ? longname : self;
	/* the name a program was started with may keep forward slashes */
	base = wcsrchr(path, L'\\');
	slash = wcsrchr(path, L'/');
	if (slash && (!base || slash > base))
		base = slash;
	base = base ? base + 1 : path;
	dirlen = (size_t)(base - path);
	len = wcslen(base);
	if (len > 4 && !_wcsicmp(base + len - 4, L".exe"))
		len -= 4;
	name = utf8(base, len);
	if (!name)
		return fail("out of memory", NULL);
	/* Windows callers may use different casing for the same ASCII alias. */
	for (char *c = name; *c; c++)
		if (*c >= 'A' && *c <= 'Z')
			*c += 'a' - 'A';
	if (alias_resolve(name, &alias))
		return 1;
	free(name);

	/* <dir>\..\clang\bin\<tool>.exe, then "<real>" [--target=… | -m…] <tail> */
	real_len = dirlen + wcslen(TOOL_DIR) + strlen(alias.tool) + 6;
	tail = command_tail();
	tool = wide(alias.tool, strlen(alias.tool));
	real = malloc(real_len * sizeof(*real));
	cmd = malloc((real_len + strlen(alias.arg) + wcslen(tail) + 4) * sizeof(*cmd));
	if (!tool || !real || !cmd) {
		fail("out of memory", NULL);
		return 1;
	}
	wcsncpy(real, path, dirlen);
	real[dirlen] = 0;
	wcscat(real, TOOL_DIR);
	wcscat(real, tool);
	wcscat(real, L".exe");

	wcscpy(cmd, L"\"");
	wcscat(cmd, real);
	wcscat(cmd, L"\"");
	if (alias.arg[0]) {
		arg = wide(alias.arg, strlen(alias.arg));
		if (!arg) {
			fail("out of memory", NULL);
			return 1;
		}
		wcscat(cmd, L" ");
		wcscat(cmd, arg);
		free(arg);
	}
	if (*tail) {
		wcscat(cmd, L" ");
		wcscat(cmd, tail);
	}

	memset(&si, 0, sizeof(si));
	si.cb = sizeof(si);
	if (!CreateProcessW(real, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) {
		/* a wide path takes at most four utf-8 bytes per unit */
		size_t detail_size = wcslen(real) * 4 + 32;
		DWORD err = GetLastError();
		char *shown = utf8(real, wcslen(real));
		char *detail = malloc(detail_size);
		int ret;

		if (shown && detail) {
			snprintf(detail, detail_size, "%s (error %lu)", shown, (unsigned long)err);
			ret = fail("cannot start", detail);
		} else {
			ret = fail("cannot start", NULL);
		}
		free(shown);
		free(detail);
		return ret;
	}
	CloseHandle(pi.hThread);
	if (WaitForSingleObject(pi.hProcess, INFINITE) != WAIT_OBJECT_0 ||
	    !GetExitCodeProcess(pi.hProcess, &code)) {
		CloseHandle(pi.hProcess);
		return fail("cannot obtain tool exit status", NULL);
	}
	CloseHandle(pi.hProcess);
	return (int)code;
}

#else
#include <unistd.h>

int main(int argc, char **argv)
{
	struct alias alias;
	const char *slash = strrchr(argv[0], '/');
	const char *base = slash ? slash + 1 : argv[0];
	size_t dirlen = slash ? (size_t)(base - argv[0]) : 0;
	char **args;
	char *real;
	int i, a;

	if (alias_resolve(base, &alias))
		return 1;
	/* the real tools are located from the alias path, so call it by path */
	real = malloc(dirlen + strlen(TOOL_DIR) + strlen(alias.tool) + 1);
	args = malloc(((size_t)argc + 3) * sizeof(*args));
	if (!real || !args) {
		fail("out of memory", NULL);
		return 1;
	}
	memcpy(real, argv[0], dirlen);
	real[dirlen] = 0;
	strcat(real, TOOL_DIR);
	strcat(real, alias.tool);

	i = 0;
	args[i++] = real;
	if (alias.arg[0]) {
		/* an argument with a space in it is two, as on the command line */
		char *split = strchr(alias.arg, ' ');

		if (split)
			*split = '\0';
		args[i++] = alias.arg;
		if (split)
			args[i++] = split + 1;
	}
	for (a = 1; a < argc; a++)
		args[i++] = argv[a];
	args[i] = NULL;
	execv(real, args);
	fail("cannot start", real);
	return 1;
}
#endif
