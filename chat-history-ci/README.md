# Isolated test only

No existing app overlay, previous verification workflow, archive pin, package ID,
or release is changed by this packet. Its two free public-repository jobs build
an alternate, explicitly pinned candidate. Each family must pass 4 hosted Keychain
and protected-file tests, one genuine provider + full native history UI cycle,
then one additional test at the device's largest real Dynamic Type setting.
The gate rejects skips, mismatched test IDs, unexpected authenticated provider
events and replay. This workflow does not publish an IPA or a beta.

See the materialized clean-ios/ChatArchiveAcceptance/README.md for private
storage behavior and limitations. No model or tool receives stored chats.
The device-only key is removed with "Erase and turn off". Synthetic simulator
accounts are used; the app's actual provider credential and real chats are not
uploaded. Hosted assurance does not verify a physical lock/unlock or install.
