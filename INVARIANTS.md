# Invariants

Rules whose breach is a design change, not a fix; changing one is the owner's decision.

- A module's folder names its home and its rule: `vendor/` holds pure copies actually vendored (published elsewhere); `modules/` holds modules published here. Only modules designed for an AI use-case are published in this repo.
- A released `vendor/` file (`module-<version>.tm`) is edited in place only to test, and that edit is never committed; committable work-in-progress lives in a draft beside it, the next version with an alpha marker (`module-1.2a1.tm`). Tcl prefers the stable release, so a committed draft changes no normal run, and a test opts in with `package prefer latest` or an explicit version. Finalising strips the marker: the change lands at the module's home as the bumped release, the release file replaces the copy here, and the draft is deleted in the same act, so a released file's history holds only whole-file adds, deletes, and replacements mirroring the home.
- What the session list shows has one in-memory home, its node store, and every mutation of it is one store operation.
- Cost facts derived from a transcript's content have one home, Karlton, each valid only while the file's mtime and size equal the stamp it was derived under; nothing outside Karlton decides whether a held fact is still good.
- The scanner is a stream producer retaining only disk-derived memos (the folder-to-cwd resolver, the session-origin cache, the arrival poll's directory mtimes).
- Tests are standalone `test/test-*.tcl` scripts that `test/run-audit.sh` finds by glob, so a new test needs no wiring: a registration list would be a second home for the suite's membership, and a test present in the directory but absent from the list would silently never run.
- A vendored `.tm` module is carried at a version its home published, byte for byte. A local edit under a number of our own invents a version with no release behind it, and a patch to reapply on every update; where a copy cannot be used as published, the adaptation goes in our own code and the copy stays identical to its release. Procedure: teatotal's `docs/vendoring.md`.
