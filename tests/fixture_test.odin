package kv_tests

import "core:bytes"
import "core:strings"
import "core:testing"

import kv "../kv"
import "fixtures/content"

/*
Files written by tagged releases (tests/fixtures, made by
tests/fixtures/gen from fixtures/content). Every build of a format version
opens the files the earlier releases of that version wrote, as they stand,
and finds exactly what they committed; so each is opened, checked with
tree_check and space_check, compared with fixtures/content entry by entry,
written to, and reopened. When kv.VERSION is raised, these tests expect
Version_Mismatch from env_open instead, under the rule on VERSION.
*/

// Written by v0.1.2, then cut after its last page in use (all zero after
// it); FIXTURE_V0_1_2_SIZE is the size v0.1.2 left it at, which the test
// restores, so the file opened is the one v0.1.2 wrote, byte for byte.
FIXTURE_V0_1_2 :: #load("fixtures/v0.1.2.db")
FIXTURE_V0_1_2_SIZE :: 1_056_768

@(test)
test_fixture_v0_1_2 :: proc(t: ^testing.T) {
	dir := temp_dir_create(t)
	defer temp_dir_destroy(&dir, DB)
	path := strings.clone(temp_dir_file(dir, DB), context.temp_allocator)
	fixture_write(t, path, FIXTURE_V0_1_2, FIXTURE_V0_1_2_SIZE)

	model := make(map[string]content.Op, context.temp_allocator)
	ops := make([dynamic]content.Op, context.temp_allocator)
	for c in 1 ..= content.COMMITS {
		clear(&ops)
		content.commit_ops(c, &ops)
		for op in ops {
			fixture_model_apply(&model, op)
		}
	}

	{
		env, err := kv.env_open(path)
		testing.expect_value(t, err, kv.Error.None)
		if err != .None {
			return
		}
		defer kv.env_close(env)

		// Both meta pages as v0.1.2 left them: commit 2 on page 0 and
		// commit 3 on page 1, of version 1.
		for slot in 0 ..< 2 {
			meta, valid := read_meta(t, env, slot)
			testing.expectf(t, valid && meta.version == 1 && meta.txn_id == u64le(2 + slot), "meta page %d: valid %v, version %d, txn %d", slot, valid, meta.version, meta.txn_id)
		}
		snap := kv.env_snapshot(env)
		testing.expectf(t, snap.txn_id == content.COMMITS && snap.depth >= 2 && snap.freelist_count > 0, "opened at txn %d, depth %d, %d free-list records", snap.txn_id, snap.depth, snap.freelist_count)
		if !fixture_expect(t, env, model) {
			return
		}

		// This build writes to it: replaces an overflow value with an
		// inline one, deletes one, adds one, and frees and reuses pages.
		txn, begin_err := kv.txn_begin(env, read_only = false)
		testing.expect_value(t, begin_err, kv.Error.None)
		if begin_err != .None {
			return
		}
		defer kv.txn_abort(&txn)
		changes := []content.Op {
			{key = "big1", len = 40, seed = 9_001},
			{key = "big2", len = -1},
			{key = "c0000", len = 12_000, seed = 9_002},
			{key = "a0002", len = -1},
			{key = "b0010", len = 300, seed = 9_003},
		}
		for op in changes {
			if op.len < 0 {
				testing.expect_value(t, kv.del(&txn, transmute([]byte)op.key), kv.Error.None)
			} else {
				value := make([]byte, op.len, context.temp_allocator)
				content.value_fill(value, op.seed)
				testing.expect_value(t, kv.put(&txn, transmute([]byte)op.key, value), kv.Error.None)
			}
			fixture_model_apply(&model, op)
		}
		if !commit_ok(t, env, &txn) || !fixture_expect(t, env, model) {
			return
		}
	}

	env, err := kv.env_open(path)
	testing.expect_value(t, err, kv.Error.None)
	if err != .None {
		return
	}
	defer kv.env_close(env)
	testing.expect_value(t, kv.env_snapshot(env).txn_id, content.COMMITS + 1)
	fixture_expect(t, env, model)
}

// Writes a fixture to `path` and grows it to `size` bytes.
@(private = "file")
fixture_write :: proc(t: ^testing.T, path: string, data: []byte, size: i64) {
	fd, err := kv.os_open(path, create = true)
	testing.expect_value(t, err, kv.Error.None)
	if err != .None {
		return
	}
	defer kv.os_close(fd)
	testing.expect_value(t, kv.os_pwrite(fd, data, 0), kv.Error.None)
	testing.expect_value(t, kv.os_truncate(fd, size), kv.Error.None)
}

@(private = "file")
fixture_model_apply :: proc(model: ^map[string]content.Op, op: content.Op) {
	if op.len < 0 {
		delete_key(model, op.key)
	} else {
		model[op.key] = op
	}
}

// Checks the latest snapshot with tree_check and space_check, and that it
// holds exactly the entries of `model`.
@(private = "file")
fixture_expect :: proc(t: ^testing.T, env: ^kv.Env, model: map[string]content.Op, loc := #caller_location) -> bool {
	if !expect_latest_ok(t, env, loc) {
		return false
	}
	txn, err := kv.txn_begin(env)
	testing.expect_value(t, err, kv.Error.None, loc = loc)
	if err != .None {
		return false
	}
	defer kv.txn_abort(&txn)
	testing.expect_value(t, kv.env_snapshot(env).entries, u64(len(model)), loc = loc)

	n := 0
	c := kv.cursor_open(&txn)
	k, v, cerr := kv.cursor_first(&c)
	for ; cerr == .None; k, v, cerr = kv.cursor_next(&c) {
		n += 1
		op, found := model[string(k)]
		if !found {
			testing.expectf(t, false, "key %q is not in the fixture", string(k), loc = loc)
			return false
		}
		want := make([]byte, op.len, context.temp_allocator)
		content.value_fill(want, op.seed)
		if !bytes.equal(v, want) {
			testing.expectf(t, false, "key %q: a value of %d bytes, want %d bytes from seed %d", string(k), len(v), op.len, op.seed, loc = loc)
			return false
		}
	}
	testing.expect_value(t, cerr, kv.Error.Not_Found, loc = loc)
	testing.expectf(t, n == len(model), "%d entries, want %d", n, len(model), loc = loc)
	return n == len(model)
}
