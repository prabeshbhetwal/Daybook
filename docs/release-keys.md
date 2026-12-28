# Backing up the two release secrets

A release needs two things that exist only on the Mac that made them. Nothing in
this repository, on GitHub or in a release can rebuild either one.

| Secret | Where `scripts/release.sh` and `build.sh` look for it | If it is lost |
|---|---|---|
| Sparkle's private EdDSA key | the login Keychain, account `Daybook` | Installed copies refuse every later update |
| The signing certificate and its private key | `~/Library/Keychains/daybook-signing.keychain-db`, whose password is the login Keychain item `daybook-signing-keychain`, account `Daybook` | A new certificate is a new identity: macOS forgets the permissions people gave Daybook (Accessibility, Input Monitoring) |

Do not count on recovering from a lost EdDSA key. Sparkle documents
[key rotation](https://sparkle-project.org/documentation/#rotating-signing-keys)
for apps signed with an Apple Developer ID, and Daybook is signed with its own
certificate. Without the key, plan on everyone installing a new copy by hand.

Keep both backups somewhere other than the release Mac: a password manager, or
an encrypted disk. Never put either in this repository, in GitHub secrets, in a
synced folder in the clear or in a chat.

## Back up

Run these in your own Terminal on the release Mac, from the repository.

1. **The update key.** Export it to a file on the encrypted disk, or export it,
   put the file's contents in your password manager and delete the file.

   ```bash
   "$(scripts/fetch-sparkle.sh)/bin/generate_keys" --account Daybook -x /Volumes/YOUR-DISK/daybook-update-key
   ```

2. **The signing keychain.** Copy the file:

   ```bash
   cp ~/Library/Keychains/daybook-signing.keychain-db /Volumes/YOUR-DISK/
   ```

3. **The signing keychain's password.** The copy is useless without it. Open
   Keychain Access, find `daybook-signing-keychain` in the login keychain, choose
   Show password, and save it in your password manager.

Do all three again after running `scripts/setup-local-signing.sh --force-replace`.

## Restore on another Mac

1. Import the update key, then confirm that it prints the public key
   `build.sh` holds as `UPDATE_PUBLIC_KEY`:

   ```bash
   "$(scripts/fetch-sparkle.sh)/bin/generate_keys" --account Daybook -f /Volumes/YOUR-DISK/daybook-update-key
   "$(scripts/fetch-sparkle.sh)/bin/generate_keys" --account Daybook -p
   ```

2. Copy the signing keychain back to `~/Library/Keychains/` and add it in
   Keychain Access (File, Add Keychain).
3. Store its password where the build looks for it. The command asks for the
   password, so it stays out of your shell history:

   ```bash
   security add-generic-password -a Daybook -s daybook-signing-keychain -T "" -w
   ```

4. Check that the restored certificate is the one the published app carries.
   The SHA-1 printed by the first command must be the one in the second
   command's `certificate leaf`:

   ```bash
   security find-identity -p codesigning ~/Library/Keychains/daybook-signing.keychain-db
   codesign -d -r - /Applications/Daybook.app
   ```

5. Run the dry run with the SHA-1 from the published app (the `certificate leaf`
   in step 4). It stops before publishing anything, and fails if either secret
   is missing or does not match. Without the first word it checks the update key
   but would accept a different signing certificate:

   ```bash
   DAYBOOK_EXPECTED_CERT_SHA1=<sha-1> scripts/release.sh <next version> --dry-run
   ```
