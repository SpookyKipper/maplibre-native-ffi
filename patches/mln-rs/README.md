# mln-rs patches: vector tile transitions

Two engine fixes that this fork carries, against `mln-rs` at
`7c072e8ce2137bcd3f74143bd044ee8569207009`, the revision `maplibre_native_ffi`
0.202612.5 builds from. `tools/deps/sync-submodules` applies them to the
`third_party/mln-rs` worktree in filename order, after the forced checkout that
puts that worktree back on the pinned files, and records what it produced so a
synced worktree is left alone. They are applied to the worktree rather than
committed, so the submodule keeps pointing at `maplibre/mln-rs`.

Upstream: not proposed to `maplibre/mln-rs`.

## 0001 fix(placement): fade symbols out over the fade duration

A continuous map steps its symbols' opacity on placement commits by the time
since the previous one, and placements ran at most once per fade duration. A
symbol that stopped showing therefore stepped by the whole fade at once: it
disappeared, one fade duration late, where it should have faded. Placements now
also run as soon as the schedule allows while anything that shows is still
fading, so the opacity follows the fade frame by frame; the frame's
`placement_fade` becomes the progress of the fade in flight rather than the time
since the last commit.

## 0002 fix(tile_store): keep departed vector tiles while their replacement loads

The stand-in a region draws while its own tile loads is the nearest loaded
ancestor of the cover, which the store pops back from the cache once it left.
With nothing to stand in, the region showed the background from the frame its
tile left until the one that replaced it loaded. A vector tile the view leaves
now stays loaded, in the cover and requesting nothing, while a tile that
replaces it may still be loading; a raster tile keeps fading out to its
replacement instead.

## 0003 fix(map): fade symbols from the first frame, not the first idle

A continuous map switched its symbol fades on when it first reached idle:
`UpdateParameters` carried `fades: self.idled`, and a placement's fade duration
is zero while that is false. A map that never idles — because something keeps
repainting, or a source never finishes loading — therefore never faded a symbol
at all, which looks exactly like the placement fixes not being there: labels
step and pop. The map's mode decides it now: a continuous map fades from its
first frame, while a still image or a tile-mode map still draws at once, which
is what those capture.

## Checks run

`cargo check -p mln-rs --all-targets` and `cargo test -p mln-rs-engine --lib` at
the tip of the series: 2040 passed, with `retention` covering both observable
behaviors (`a_tile_the_view_leaves_stands_in_while_its_replacement_loads`,
`a_tile_the_view_leaves_stands_in_without_a_cache`,
`a_tile_the_view_leaves_is_held_for_its_symbols_fade`). The one lib test that
fails in the sandbox these were written in is
`storage::ureq_transport::tests::falls_back_from_an_address_that_drops_connects`,
which passes with that sandbox's proxy variables unset and is untouched by
either patch. The integration tests under `tests/` need a GPU backend.
