# Heroes 3 HD iPhone Duo Patch

![Heroes III HD running on an iPhone Duo, folded and unfolded](screenshot.png)

Runs the iPad-only **Heroes of Might & Magic III HD Edition** full screen on the iPhone Duo, on both
displays, and rescales it when you fold and unfold.

## Prerequisites

- **Mac** with **Xcode**, your Apple ID added in Xcode > Settings > Accounts
- **iPhone Duo**, connected, unlocked, Developer Mode on
- **Your own `.ipa`** of the game, version 1.2.0 ([details](#the-game-file))
- About 4 GB of free disk space

Run any app from Xcode on the phone once beforehand, so Xcode creates a signing profile for it.

## Install

Paste into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/thearchitected/heroes3-duo-patch/main/heroes3-duo.sh | bash
```

Pick your `.ipa` when asked. The script checks it, writes a patched copy next to it, then offers to
sign, install and launch the game on your iPhone. It takes about two minutes, and your original
file is not changed.

<details>
<summary>Other ways to run it</summary>

Download `heroes3-duo.sh` to read it first, then:

```bash
bash heroes3-duo.sh
```

Without dialogs:

```bash
bash heroes3-duo.sh --ipa /path/to/game.ipa --install xcode
```

`--install none` only creates the patched file. No Xcode is needed for that.

</details>

> With a free Apple ID the game stops opening after 7 days and must be installed again.
> A paid Apple Developer account extends that to a year.

## The game file

**The game is not included and not linked here.** Bring your own `.ipa`:

- version **1.2.0**
- **64-bit (arm64)**
- **decrypted**

The script checks all three. It does not decrypt anything.

## Disclaimer

- **We do not support piracy.** Use this only with a copy of the game you have the right to use.
- **No game files here.** The patch only modifies the `.ipa` you provide. It contains no game code,
  assets or source, and none will be provided.
- **Your responsibility.** Installing modified, unofficial software is at your own risk. Obtaining
  and decrypting the game may be restricted by law where you live.
- **No warranty.** Tested on one iPhone Duo with iOS 27.
- Not affiliated with Ubisoft or Apple. Heroes of Might & Magic is a trademark of Ubisoft.

## What the patch changes

- Keeps the 64-bit code and removes the 32-bit code.
- Marks the game as built for iOS 27.1, which is what unlocks the Duo's full inner display.
- Adds a small helper library, `DuoShim.dylib`, that supplies the app structure iOS 27 requires,
  points the game at the right display, and rescales the picture on fold and unfold.
- Edits `Info.plist`: iPhone support, launch screen, scene setup.

The game's own code is otherwise untouched.

## Known limits

- Launch it **unfolded** for a sharp inner display. Launched folded, it looks softer when opened.
- Unfolded and held the tall way, the picture is a landscape strip with black bars.
- Game Center does not work.

## Other tools and platforms

- **Sideloadly, AltStore:** these sign and install an `.ipa` without Xcode and can potentially be
  used with the patched file from `--install none`. Not tested.
- **Windows, Linux:** the patch itself does not need a Mac. Ask your AI coding agent to port
  `heroes3-duo.sh`; it is commented step by step.

## Source

`heroes3-duo.sh` is generated from the files in `src/`: the script template, the helper's source
(`DuoShim.m`), and two scripts that rebuild the helper files and the final script.
