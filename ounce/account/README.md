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
- When the Apple ID has its maximum of certificates, the person chooses which to revoke; the certificates in Ounce's
  own provisioning profile are never offered (revoking one would stop Ounce itself from starting).
- `cargo run --example signin_check -- <folder>` on the Mac checks the way to Apple (anisette and the sign-in) with an
  address that has no account: it must end with Apple's "-20970" answer.
