/*
Package kv is an embedded, memory-mapped key/value store modelled on LMDB.

Data lives in a single file as a copy-on-write B+tree. Reads are zero-copy:
returned slices point straight into a read-only mapping of the file.
*/
package kv

// Page offsets are computed and sliced with `int`, and the whole database is
// mapped into the address space, so only 64-bit targets are supported.
#assert(size_of(int) == 8, "kv requires a 64-bit target")

// Page number: the index of a page within the database file.
Pgno :: distinct u64

// Transaction id. Every commit produces the next id.
Txn_Id :: distinct u64

Error :: enum u8 {
	None,
	Not_Found,
	Map_Full,
	Key_Too_Large,
	Corrupted,
	Io,
	Txn_Read_Only,
	// Another handle (in this or another process) holds the database lock.
	Locked,
	// An option or argument is out of range, such as an invalid page size.
	Invalid_Argument,
	// Memory couldn't be allocated: for the environment, its reader table
	// or a write transaction's page lists, or the dirty-page pool's memory
	// couldn't be committed. (The pool's size never limits put or del:
	// it spills instead.)
	Out_Of_Memory,
	// The call is valid, but this platform can't answer it:
	// env_resident_check on macOS, which has no per-range source for the
	// pages mapped into the process (KV-I-0004 D10).
	Unsupported,
	// A commit failed after its first sync began (the sync itself, the
	// meta-page write or the final sync), so the file may hold a meta page
	// this process never published. Writing on would risk overwriting the
	// pages it points at, so every later txn_begin(rw) on this Env returns
	// Poisoned; reads carry on at the last published commit. env_close and
	// env_open recover from whatever the file holds (KV-I-0005 D7).
	Poisoned,
}

// "ODKV" when read as bytes from the start of the meta struct.
MAGIC   :: 0x564B_444F

/*
VERSION is the version of the on-disk format: the u32 at offset 4 of the
Meta on each meta page (meta.odin). Creation and every commit write it, and
env_open takes a meta page carrying it and no other: a meta page of another
version is passed over as a damaged one is, so a file whose two meta pages
both carry another version opens as Corrupted. Nothing migrates a file from
one version to the next.

The rule is the contract: VERSION is raised exactly when the file's bytes
change meaning, or a reader stops accepting bytes it accepted; never
otherwise. The bytes are the whole file:

- the meta pages: every field of Meta, and its checksum (meta.odin);
- branch and leaf pages: the page header, the slot array, the node layouts
  and flags (page.odin), and the tree they make, keys in memcmp order;
- overflow runs (overflow.odin), and the free-list run with its records and
  their txn_id tags (freelist.odin);
- which files open at all, a new file's two all-zero pages included
  (env_open).

Giving a meaning to bytes no release has given one raises it too, since an
earlier release would misread the file or refuse it: the fields written as
zero and read by nothing (Meta.flags, Meta._reserved, Page_Header._reserved),
or a page size, page flag or node flag that readers refuse today. Nothing
else raises it: not which pages a commit allocates or reuses, how the file
grows, the size and order of writes and syncs, anything held only in memory,
the API, or performance. (v0.1.1 changed when free-list runs are reused and
v0.1.2 cut writes at 64 KiB; neither raised it.)

MAGIC, the place of the meta pages (pages 0 and 1, the Meta at META_OFFSET)
and the offsets of `magic` and `version` within the Meta are outside the
rule: they never change, so any release can find a file's version.

So VERSION, and not the release tag, is what an application keeping a file
across library releases compares with the version its file was written at.
Equal means this build reads the file as it stands, and earlier builds of
the same version read what it writes; different means this build doesn't
read it, and the application refuses or migrates the file before env_open
meets it. Checked at build time, `#assert(kv.VERSION == 1)` beside the pin
fails the build on a bump that changes the format instead of the first
open. A patch release never raises it.
*/
VERSION :: 1

DEFAULT_PAGE_SIZE :: 4096
// Page sizes are powers of two in this range. The upper bound comes from the
// u16 slot offsets and `upper` field in the page header.
MIN_PAGE_SIZE :: 4096
MAX_PAGE_SIZE :: 32768

// Page_Header.flags
PAGE_BRANCH   :: 0x01
PAGE_LEAF     :: 0x02
PAGE_OVERFLOW :: 0x04
PAGE_META     :: 0x08
// The first page of the free-list run (see freelist.odin).
PAGE_FREELIST :: 0x10

// Leaf_Node_Header.flags: the value lives in an overflow run and the node
// stores its first page number instead of the value bytes.
NODE_BIGDATA :: 0x01

page_size_valid :: proc "contextless" (page_size: int) -> bool {
	return page_size >= MIN_PAGE_SIZE && page_size <= MAX_PAGE_SIZE && page_size & (page_size - 1) == 0
}
