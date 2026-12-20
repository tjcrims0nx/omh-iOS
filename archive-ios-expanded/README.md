# Expanded embedded iPhone/iPad unsigned archive

This is a test-branch archive, not a release. Do not push its trigger on a failed or incomplete candidate. A simulator tests a build of the accepted source for its own platform; it does not test the unsigned physical-device executable or an in-place upgrade.

After both legs of the same expanded proof run pass, pin its workflow commit, applied Git trees and overlay digest in `candidate.json`; copy the exact run ID/attempt, both job IDs and both screenshot artifact IDs and SHA-256 digests from GitHub. The included pins identify the accepted run 50598426266 and the matching V2 guest. A red run cannot authorize an archive. Never change a pin to make different runs look green together.

The Linux gate checks the two expected jobs and every step, reads the 17 hosted and five UI XCTest outcomes per platform from the sealed job logs, and requires each trusted verifier's success line and actual screenshot files/digest manifest. The gate verifies the independently pinned guest artifact ZIP, both exact V2 markers and SHA-256 of the actual runtime inside the guest tar. It keeps only a JSON receipt, not logs or keys. The Mac job uses the exact accepted source/overlay and bundled Linux image, rechecks the downloaded guest against the sealed proof, then packages and inspects the unsigned ARM64 iPhoneOS archive and its checksum. No keys, device installation, signing, GitHub release, push to main, or store publication are performed. The optional external terminal is not part of this evidence.

Run the local rejection tests in under a minute:
```sh
python3 archive-ios-expanded/test_acceptance.py -v
```
