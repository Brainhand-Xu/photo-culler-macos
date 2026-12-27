# Photo Culler 1.0

[简体中文](README.md) · English

I built Photo Culler with the help of AI to sort my photos faster on my Mac. I used to pick a shot, find the JPG or RAW I wanted, then switch folders to put it away. Now one number key tells the app both which file I want and where it should go.

I use `1` for a JPG I can share straight from the camera, `2` for a RAW I want to edit in Lightroom, and `D` to queue a reject. With the arrow keys to flip through the photos, I can get through hundreds of shots and leave the actual moving and cleanup until the end.

I do most of my photo editing on a Mac, so that’s the only version I’ve made so far. Since I can get to my iPhone photos through Apple Photos on the Mac, I wanted to be able to sort those here too. I made a few changes specifically for the way Photos handles albums, favorites and Live Photos.

![Browsing a travel shoot on the card](docs/guide/en/hero.jpg)

[Walkthrough](#a-500-shot-walkthrough) · [Maps and more](#maps-and-more) · [iPhone photos](#sorting-iphone-photos) · [Installation](#installation-and-language)

## Why I built it

I love taking photos and I love traveling. Put those two things together and I end up with hundreds of shots from a trip, sometimes well over a thousand. I have no idea how many I’ve taken until I get back to the hotel, put the SD card in my Mac and wonder how on earth I managed to take that many.

Take the photos of Mount Fuji below. The first one looks pretty good. Then I look at the next one and think I liked the framing in the first one a little better. A few frames later there’s another one just like it. By the time I’ve gone back and forth and zoomed in to check focus, I might keep one or two of them.

Now imagine doing that at every stop on the trip. And I still have to put the files somewhere.

I go through the photos on the card first. Only when I find one I like do I put it in the folder for that place. I also shoot JPG and RAW together. Sometimes I’m perfectly happy with the JPG and there’s no reason to open Lightroom. Other times I like the shot but want to work on the exposure or the colors, so I just want the RAW. Even shots I took standing in the same spot can end up in different folders.

Then I’d look at the card and there’d still be a pile of files on it. Say I find a RAW of Mount Fuji. Did I already take the JPG, or did I miss that shot altogether? After a few hundred photos, how am I supposed to remember? I’d go back through the folders to make sure before deleting anything.

The semester before the summer of 2026 was when I first started using AI a lot for my studies and for programming. I was pretty impressed by what it could do by then. That August I was on another trip, sorting through photos again, when it occurred to me that I knew exactly how I wanted to do this. Why not try building it myself with a little help from AI?

That’s how Photo Culler started. Over the next few months I took it on my trips and used it at the hotel every evening. Some things that seemed perfectly convenient when I was writing the app got old pretty quickly a few hundred shots in. I’d change them, take it on the next trip and try again.

## A 500-shot walkthrough

I had Codex pick 500 shots from my SD card for this walkthrough. We used copies of all 1,000 files, a JPG and a RAW for each shot. Use `←` and `→` to compare frames, then press the number for the folder you want.

| My decision | Key | What gets marked |
| --- | :---: | --- |
| Reject this shot | `D` | Queue both files for deletion |
| Ready to share | `1` | JPG → JPG folder |
| Edit later | `2` | RAW → Lightroom folder |

### 1. Set up two number keys

I made two folders for this example, JPG and Lightroom. Click **Manage** next to **Folders**. Set `1` to the JPG folder with **JPG only** and `2` to the Lightroom folder with **RAW only**. Save the settings. I want to reject both files together, so I select **Both** next to **D key**.

You can pick your own folders and keys. If I visited one place in the morning and another in the afternoon, I could use the other two keys for a second pair of folders. That way I’ve already sorted the photos by location by the time I’m done picking them.

![Each folder accepts one format](docs/guide/en/setup.jpg)

### 2. Three shots from the trip

The train came out blurry, so I press `D` without choosing a format. Both files turn red, but they’re still on the card. Return to the shot and press `D` again to take it out of the queue.

![Both files of a blurred train shot are queued](docs/guide/en/reject.jpg)

I like the colors straight out of the camera in this shot of Mount Fuji, so I press `1` for the JPG and leave the RAW alone for now. I press `→` and find I’ve taken almost the same shot several more times from the same spot. I press `D` on each of the extras to queue it for deletion.

![A JPG ready to share](docs/guide/en/jpg.jpg)

I like this shot of a train in Shinjuku, but I want to work on it in Lightroom. I press `2` for the RAW, then `→` to move on. Once I’ve moved the files, I can import the whole folder into Lightroom.

![A train in Shinjuku at night, with the RAW marked for editing](docs/guide/en/raw.jpg)

Auto-advance kicks in once both files have a decision. Use the right arrow when choosing just one. To keep both in separate folders, press `1` and then `2` on the same shot.

### 3. Review the rejects, then move the keepers

I picked 100 JPGs to share and 60 RAWs to edit. That leaves 340 shots I don’t want. I open **Queue** and check that all 340 pairs are there, 680 files in total.

Click **Review deletion**. By default, the files go to the Trash. To skip the Trash, turn on permanent deletion under **Advanced**, type `DELETE` and confirm.

![Both files of each rejected frame appear in the queue](docs/guide/en/first.jpg)

Click **Save** at the top right, check both destinations, then click **Move files**. The number keys only marked the files. This step moves the 100 JPGs and 60 RAWs off the card and into their respective folders.

![Review the two folders and file counts before moving](docs/guide/en/move.jpg)

### 4. What about the 160 files still on the card?

The JPG of Mount Fuji is on my Mac now, but the RAW is still on the card. For the train in Shinjuku, it’s the other way around. This is where I used to start matching up filenames.

Open **Grid** and choose **Filed**. Under **Format status** I can see which shots I kept the JPG from and which ones I kept the RAW from. If I change my mind about Mount Fuji and think I might like to edit it someday, I can still find the RAW here and keep it too.

Once I’ve checked that the files on my Mac open properly and I have backups, I can go through what’s left in two batches.

![Two groups of remaining files in the grid](docs/guide/en/fate.jpg)

- **JPG pending · 60 shots.** The RAWs have moved. Open this group and review it before choosing **Queue all JPGs**.
- **RAW pending · 100 shots.** The JPGs have moved. Choose **Queue all RAWs** only if you're sure you won't need the extra editing latitude.

<details>
<summary>See both filtered views and the final queue</summary>

![Review the 60 JPGs corresponding to saved RAWs](docs/guide/en/jleft.jpg)

![Review the 100 RAWs corresponding to saved JPGs](docs/guide/en/rleft.jpg)

![One file per frame in the second queue](docs/guide/en/last.jpg)

</details>

Each bulk action covers the entire matching group in the current scope. Handle any exceptions individually first. Back in **Queue**, expect 160 shots and 160 files. After this second review, the keepers are **100 ready-to-share JPGs and 60 RAWs for editing**.

> **Check before deleting.** The queue covers the entire source, including other dates. Files go to the Trash by default. Permanent deletion requires enabling the advanced option, typing `DELETE` and confirming. It cannot be undone.

## Maps and more

### Pick out just the shots near Mount Fuji

I often visit several places in a day. If I only want to edit the photos I took around Mount Fuji, filtering by date still leaves me with shots from all the other stops. If the photos have location data, I can pick out just the ones I want on the map.

In **Grid → Place**, click **Select area** and drag a loop around Mount Fuji. When I let go, I’m down to the 11 shots inside the loop. I can go back to **Cull** and pick my favorites from those 11.

![Drawing a loop around Mount Fuji](docs/guide/en/area.jpg)

You can also click at least three points along the boundary, then click the first point to close the shape. Click **Exit selection** to stop drawing or **Clear** to see the whole shoot again.

<details>
<summary>Batch by date and check focus</summary>

Click a date in **Grid** to see that day’s shots. Use the arrow keys to move from photo to photo and press the folder’s number key on each shot you want to file there. Double-click a thumbnail to open it in **Cull**.

![Three frames selected on the same day](docs/guide/en/batch.jpg)

When several frames look almost identical, I check which one is sharpest. **Double-click the photo to zoom in**, drag to inspect the detail you want, then double-click again to zoom out. You can also enter a filename or number in the search box on the filmstrip.

![Checking detail on the summit](docs/guide/en/zoom.jpg)

</details>

<details>
<summary>Find bursts, similar shots and possible focus issues</summary>

Open **Scan** and click **Scan**. This smaller example uses 28 shots. Compare bursts and lookalikes, then check for missed focus, camera shake and exposure issues.

![Comparing similar frames](docs/guide/en/scan.jpg)

Choose **Review others** to inspect the suggested rejects. Confirming adds them to the queue. You can still undo the batch.

![Reviewing the suggested rejects](docs/guide/en/review.jpg)

</details>

<details>
<summary>Verify backups, track progress and undo moves</summary>

Set your backup location under **Archive folders**. Verification only queues files that have a separate, byte-identical copy outside the source. Matching names alone don't qualify.

![Verifying archived copies](docs/guide/en/match.jpg)

Open **Progress** to see where you left off. I’ve seen all 500 shots, so why am I still below 100%? For 160 of them I’ve only decided what to do with one file. Open **Activity** to check the move and undo eligible actions.

![Progress after the first pass](docs/guide/en/progress.jpg)

![Checking a move in Activity](docs/guide/en/log.jpg)

</details>

## Sorting iPhone photos

If your iPhone photos have synced to Apple Photos on your Mac, choose the system photo library in Photo Culler and grant access. I browse by album or date range and use two keys most of the time.

- **Press `D` to queue a photo for deletion.** You can review it in **Queue** before deleting it.
- **Press `F` to favorite a photo.** I might keep several frames from a burst, but there’s usually one I like best. I press `F` on that one so I can find it in Favorites after syncing.

The `1` through `4` keys now select albums. When you finish a batch, click **Sync** at the top right to review and confirm album and favorite changes.

For a Live Photo, press and hold the image to play it. Release to stop.

Photos handles each shot as a single item, so there’s no second file to clean up. Deletion needs separate confirmation and moves the photo to Recently Deleted. Changes may sync to your phone through iCloud Photos.

![Press F to favorite a photo or D to queue it in Apple Photos](docs/guide/en/photos.jpg)

## Appearance and settings

<details>
<summary>Dark mode, language and shortcuts</summary>

Use the appearance button in the toolbar to switch to dark mode. Click the gear to adjust language and auto-advance, or the question mark to see all shortcuts.

![Dark mode](docs/guide/en/dark.jpg)

![Language and auto-advance settings](docs/guide/en/settings.jpg)

![Keyboard shortcuts](docs/guide/en/keys.jpg)

</details>

## Installation and language

You’ll need an Apple Silicon Mac running macOS 26 or later.

[Download the app](https://github.com/Brainhand-Xu/photo-culler-macos/releases/download/v1.0/PhotoCuller-1.0-arm64.zip), unzip it and drag `照片筛查器.app` to Applications. Python and Pillow are bundled. This build is ad hoc signed and has not been signed with a Developer ID or notarized by Apple. To build from source, see the instructions below.

**If your Mac can’t verify the developer or check the app for malware on first launch**

1. Double-click `照片筛查器.app`. If it opens normally, skip the next two steps.
2. If macOS blocks it, dismiss the alert. Only proceed if you trust the download and got it from this repository’s Releases page. Go to Apple menu → **System Settings → Privacy & Security** and scroll down to **Security**.
3. Find the notice for 照片筛查器, click **Open Anyway**, then confirm and authenticate when prompted. The option is usually available for one hour after you try to open the app.

If macOS says the app is damaged or will harm your computer, stop the installation. [Apple’s instructions](https://support.apple.com/guide/mac-help/mh40616/mac)

Click the gear at the top right and choose System, 简体中文 or English under **Language**. The change takes effect immediately and persists across launches. macOS controls the app name in Finder and the language of system permission prompts.

| SD card controls | Action |
| --- | --- |
| `←` `→` | Previous or next photo |
| `1`–`4` | Choose a destination folder |
| `D` | Add to or remove from the deletion queue |

## Before working with originals

Try a few copies first and keep an independent backup. Rescan if you edit or replace files in Finder. Avoid running two versions on the same source at once.

- **The deletion queue covers the entire source**, even when you’re viewing a single day. Files go to Trash by default. If that fails, they stay in place. Permanent deletion requires typing `DELETE` in English or `删除` in Chinese and cannot be undone.
- Apple Photos treats each photo and its paired resources as one item. Deleting requires system confirmation and moves the item to Recently Deleted. With iCloud Photos enabled, changes may sync across devices.
- Sharpness analysis, similarity checks and location grouping run on your Mac. Apple Maps and iCloud Photos may use the network. Read the [privacy notes](PRIVACY.en.md).

## Build and test

Install Xcode with the macOS 26 SDK, Python 3.11 universal2 from python.org and Pillow 12.2.0. The build script copies local dependencies without downloading them. It replaces the app in the project folder only after verifying its signature and keeps the previous build in `.build/`.

```sh
bash 构建APP.command
bash tests/test_language.sh
HOME="$(mktemp -d)" python3 -B -m unittest discover -s tests
codesign --verify --deep --strict 照片筛查器.app
```

The interface and Photos integration live in `app/Studio`, native helpers in `app/Tools`, and the local service in `server.py` and `culler`. The scripts in `tools` assemble the runtime.

## License

[GNU GPL version 3](LICENSE) (`GPL-3.0-only`) permits use, modification, commercial use and paid redistribution. You can keep modifications private when using them personally or within your organization.

When distributing the software, retain copyright and license notices and include the full license. Mark changes and dates in modified versions and license the entire covered work under GPLv3. When distributing binaries, provide the complete corresponding source as required by Section 6. The app archive includes the source and build scripts in `PhotoCuller-1.0-source.zip`.

This software comes without warranty to the extent permitted by law. Python, Pillow and other third-party components retain their own licenses, included in `Contents/Resources`.
