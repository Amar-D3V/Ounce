# Ounce account

Gets the signing certificate LiveContainer signs games with, on the iPhone: the person signs in with the Apple ID Ounce
was installed with (as SideStore does), and Ounce asks Apple's developer services for a development certificate of
that team, with a private key made on the device. Built as `OunceAccount.framework` (`ounce/app/prepare.sh`); the home
screen opens it (`ounce/home/OunceAccount.swift`).

- Apple's sign-in (SRP, two-factor), the anisette data it requires and the developer services are
  [isideload](https://github.com/nab138/isideload) (MIT). Anisette comes from a community server
  (`ani.iloader.app`, isideload's default); the password goes only to Apple.
- The private key and the anisette state stay in the app's Application Support (`Ounce/Account`), so a later sign-in
  finds the same certificate instead of making another.
- When the Apple ID has its maximum of certificates, the person chooses which to revoke; the certificate Ounce itself
  is signed with is never offered (revoking it would stop Ounce from starting).
- With the certificate it downloads a fresh provisioning profile for Ounce's App ID, which lists the team's current
  certificates: iOS only runs code signed with a certificate an installed profile lists, and a free account's profile
  lasts a week. `ounce_device_install_profiles` installs it on the iPhone itself through its misagent service
  ([idevice](https://github.com/jkcoxson/idevice), MIT), reached over LocalDevVPN at the device's address (`10.7.0.1`)
  with a pairing file, as SideStore refreshes apps; it then removes the older profiles of the same App ID
  (`ounce/home/OunceDevice.swift`). So a new certificate works at once, and the same sign-in refreshes Ounce weekly.
- `cargo run --example signin_check -- <folder>` on the Mac checks the way to Apple (anisette and the sign-in) with an
  address that has no account: it must end with Apple's "-20970" answer.
- `cargo run --example device_profiles -- pair <file>` writes the pairing record of the iPhone connected to the Mac
  (usbmuxd); `… install <file> <address> [profile …]` installs profiles over the network, as Ounce does on the
  device (no profile: only connects).
