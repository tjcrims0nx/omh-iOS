# On-device workspace check receipts

This feature builds on the previous expanded embedded iOS app tree
`8e9fa424f627304828946f4deb1de0d525c6aa2d`. The guest image, runtime and
authorization routes do not change. The new feature appears at On-device
Harness → Workspace history. No scans occur on boot or on behalf of a model.
An explicit review displays eligible completed reads of the installed example
from sealed guest images. The operator can select and save receipts, which
remain available after relaunch without another scan. This is not an import of
chats or arbitrary task history; counters in the new live guest are its own.

Eligible rows must be v2 Harness queue rows with a UUIDv4, `completed`,
`workspace.read`, exact fixed example filename and expected fixed result.
Only the image digest and task UUID are ever persisted. No file content,
paths, credentials, grants, shell commands, raw task payloads or executable
state enter the archive. Archives never requeue a task or write to a guest.
At most 24 sealed images, 128 directory entries, 2 MiB per snapshot, 8,192
tasks per snapshot and 512 eligible receipts are admitted. Unsafe inputs
and over-limit data do not produce a misleading empty or partial archive.
The existing guest, including its own fakefs database and private data, is
never modified by this feature.

The index is app-owned in Application Support/OMHWorkspaceReceipts/v1.index,
one `<64 lowercase hex> <UUIDv4>\n` line per receipt, sorted and unique. Saves
revalidate the selection and atomically replace one bounded index under a
nonblocking exclusive lock. A pending write never supersedes the previous
committed index. No keychain or additional entitlements are involved.

## Reproduction

1. Materialize the full pinned candidate using the sibling
   `native-expanded/native-expanded-overlay.patch` on base
   `8cc285b3ffead598baae3f8536141b80ce4174c8` exactly as in the expanded
   simulator workflow. Its full candidate app tree is
   `2651b1f94f07bf4598e56b8b9ec815da67b9b0a0`; do not apply a second
   product patch. The separately verified V2 guest and its digest are unchanged.
2. For the actual storage core on Linux with a C compiler, Node, Python 3,
   SQLite 3 with JSON1 and SQLite development headers installed:

   ```sh
   cc -D_GNU_SOURCE -std=c11 -O2 -Wall -Wextra -Werror -fPIC -shared \
     clean-ios/Embedded/OMHHistory.c -lsqlite3 -o /tmp/libomhhistory.so
   python3 /path/to/receipt-history-proof/test-history.py /tmp/libomhhistory.so /path/to/pinned-openmind-harness
   ```

The harness checkout **must** be pinned to
`0f6648944df1a5fb267ed5e16f4042b4bf66d1d9`. Tests execute the pinned
TaskQueue and actual workspace.read handler on a synthetic app support tree.
These are not substitutes for Xcode and genuine in-place iOS install tests.
Use the candidate UI on a retained iPhone/iPad simulator, seed history on
the older installed build, and verify real source identity and absence of
unrequested writes or replay. Do not treat a clean-install test as an upgrade.
