# Install AbacusPad on your iPad

The build is unsigned, so iPadOS will not install it on its own.
Use one of these signing tools on your computer (or on the iPad):

## AltStore / SideStore (free Apple ID)
1. Install AltStore on the iPad and connect it to your computer once.
2. In AltStore: My Apps, "+", pick `AbacusPad-unsigned.ipa`.
3. AltStore signs it with your Apple ID and installs it.
   The app then needs a refresh every 7 days.

## Sideloadly (Windows/Mac)
1. Open Sideloadly, drop `AbacusPad-unsigned.ipa` in.
2. Enter your Apple ID, press Start.
   (An app-specific password is needed if 2FA is on.)

## TrollStore (no expiry)
1. Install TrollStore on the iPad (supported iOS versions only).
2. Share the IPA to TrollStore and tap Install.

## First run
1. Pick **Alpine Linux** in the setup screen (it is the default) and let the
   container install.
2. Open the menu (top left), tap **API key and setup**, paste your Abacus API
   key, tap Save.
3. Open the menu again, tap **Install CLI in Alpine**, and wait for it to
   finish. It installs Node.js and `@abacus-ai/cli` in the guest.
4. Type a message and press send.

If the CLI is not on the PATH after install, open the terminal (top right) and
run `which abacusai`. The npm global bin is usually
`/usr/local/bin` or `~/.npm-global/bin`.
