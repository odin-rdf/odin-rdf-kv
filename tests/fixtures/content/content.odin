package fixture_content

import "core:fmt"

/*
What the fixture files under tests/fixtures hold: COMMITS commits on a new
file at the default page size, each a list of puts and deletes that is a
function of the commit number alone. The generator (tests/fixtures/gen)
makes them with a tagged release, and tests/fixture_test.odin checks that
the file a release wrote holds exactly this. Never change what a commit
does: the files already written would no longer match it.

The three commits make the structures a later build must read: a tree of
depth 2, overflow runs (one replaced, so its old run is freed), deletes,
and a free list at the last commit.
*/

COMMITS :: 3

// A change to one key: a put of `len` bytes, filled by value_fill from
// `seed`, or a delete (`len` < 0).
Op :: struct {
	key:  string,
	len:  int,
	seed: u64,
}

// Appends commit `c`'s changes (from 1) to `ops`, in the order they are
// made. Keys are in the temp allocator. A key may appear more than once;
// the later change wins.
commit_ops :: proc(c: int, ops: ^[dynamic]Op) {
	switch c {
	case 1:
		for i in 0 ..< 400 {
			append(ops, Op{key = fmt.tprintf("a%04d", i), len = 20 + i % 50, seed = u64(i)})
		}
		append(ops, Op{key = "big1", len = 9_000, seed = 1_001})
		append(ops, Op{key = "big2", len = 20_000, seed = 1_002})
	case 2:
		for i in 0 ..< 400 {
			if i % 3 == 0 {
				append(ops, Op{key = fmt.tprintf("a%04d", i), len = -1})
			}
		}
		append(ops, Op{key = "big1", len = 6_000, seed = 2_001})
		for i in 0 ..< 50 {
			append(ops, Op{key = fmt.tprintf("b%04d", i), len = 100, seed = 2_100 + u64(i)})
		}
	case 3:
		for i in 0 ..< 400 {
			if i % 5 == 1 {
				append(ops, Op{key = fmt.tprintf("a%04d", i), len = 30 + i % 7, seed = 3_000 + u64(i)})
			}
		}
		append(ops, Op{key = "b0007", len = -1})
	case:
		panic("no such commit")
	}
}

// Fills `buf` with the bytes of a value made from `seed`.
value_fill :: proc(buf: []byte, seed: u64) {
	x := seed * 0x9e3779b97f4a7c15 + 1
	for i in 0 ..< len(buf) {
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		buf[i] = byte(x)
	}
}
