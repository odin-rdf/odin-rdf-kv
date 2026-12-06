package fixture_gen

import "core:fmt"
import "core:mem"
import "core:os"
import "core:sys/posix"

import kv "kv:kv"
import "../content"

/*
Writes a fixture file (tests/fixtures) with the kv package of a tagged
release, which the collection `kv` names:

	git archive <tag> kv | tar -x -C <dir>
	odin run tests/fixtures/gen -collection:kv=<dir> -- <out>

It makes content.COMMITS commits on a new file at <out> (which must not
exist), checks each with tree_check and space_check, then cuts the file
after its last page in use: the rest is the file's growth step, all zero
(checked here), and tests/fixture_test.odin restores the size it prints.
Nothing else of what the release wrote is changed.
*/
main :: proc() {
	if len(os.args) != 2 {
		fail("usage: gen <out>")
	}
	path := os.args[1]
	cpath := fmt.ctprintf("%s", path)
	if posix.access(cpath, {}) == .OK {
		fail("%s exists", path)
	}

	env, err := kv.env_open(path)
	if err != .None {
		fail("env_open: %v", err)
	}
	ops := make([dynamic]content.Op)
	value := make([]byte, 32_768)
	for c in 1 ..= content.COMMITS {
		txn, berr := kv.txn_begin(env, read_only = false)
		if berr != .None {
			fail("commit %d: txn_begin: %v", c, berr)
		}
		clear(&ops)
		content.commit_ops(c, &ops)
		for op in ops {
			key := transmute([]byte)op.key
			if op.len < 0 {
				if derr := kv.del(&txn, key); derr != .None {
					fail("commit %d: del %s: %v", c, op.key, derr)
				}
				continue
			}
			content.value_fill(value[:op.len], op.seed)
			if perr := kv.put(&txn, key, value[:op.len]); perr != .None {
				fail("commit %d: put %s: %v", c, op.key, perr)
			}
		}
		if cerr := kv.txn_commit(&txn); cerr != .None {
			fail("commit %d: txn_commit: %v", c, cerr)
		}
		check(env, c)
	}

	snap := kv.env_snapshot(env)
	page_size := env.page_size
	if snap.depth < 2 || snap.freelist_count == 0 {
		fail("the last commit has depth %d and %d free-list records: the fixture must have a branch level and a free list", snap.depth, snap.freelist_count)
	}
	kv.env_close(env)

	fd := posix.open(cpath, {.RDWR})
	if fd < 0 {
		fail("open %s", path)
	}
	defer posix.close(fd)
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK {
		fail("fstat %s", path)
	}
	size := int(st.st_size)
	used := (int(snap.last_pgno) + 1) * page_size
	tail := make([]byte, size - used)
	if posix.pread(fd, raw_data(tail), uint(len(tail)), posix.off_t(used)) != len(tail) {
		fail("pread %s", path)
	}
	if !mem.check_zero(tail) {
		fail("the bytes after page %d are not all zero", snap.last_pgno)
	}
	if posix.ftruncate(fd, posix.off_t(used)) != .OK {
		fail("ftruncate %s", path)
	}
	fmt.printfln("%s: txn %d, %d entries, depth %d, last_pgno %d, %d free-list records; written %d bytes, cut to %d", path, snap.txn_id, snap.entries, snap.depth, snap.last_pgno, snap.freelist_count, size, used)
}

@(private = "file")
check :: proc(env: ^kv.Env, c: int) {
	txn, err := kv.txn_begin(env)
	if err != .None {
		fail("commit %d: txn_begin(read): %v", c, err)
	}
	defer kv.txn_abort(&txn)
	if ok, reason := kv.tree_check(&txn); !ok {
		fail("commit %d: tree_check: %s", c, reason)
	}
	if ok, reason := kv.space_check(&txn); !ok {
		fail("commit %d: space_check: %s", c, reason)
	}
}

@(private = "file")
fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprintfln(format, ..args)
	os.exit(1)
}
