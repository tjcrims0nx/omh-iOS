# Managed embedded iPhone/iPad unsigned archive

This test-branch archive does not sign, install or publish the app. It is one
ARM64 iPhoneOS artifact supporting both iPhone and iPad. It includes the managed
idle and large-text Harness fixes and the manually retained built-in workspace
receipts, not the separate chat-archive or terminal prototypes.

The gate pins two 22/22 full simulator lanes and two 2/2 retained-install
lanes on the same wrapper and exact device build source. It checks the
approved read before and after genuine idle, explicit stop, the maximum
iPad text audit and new/old receipt identity without replay. Screenshot ZIP
SHA-256 and the candidate source receipt are rechecked. No runner logs,
user input, or credentials are exported.

The original audited V2 guest archive and its build's two raw completion
receipts are pinned separately. The gate independently materializes the old
source and the latest verified app, compares the bundled guest payload
inputs and installed runtime hash, and records the new native host-engine
Git tree. The Mac packaging stage checks those exact pins and the downloaded
guest again. A simulator does not prove physical install or signed upgrade.

Local fail-closed fixture checks: `python3 archive-ios-expanded/test_acceptance.py -v`.
