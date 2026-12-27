# Photo Culler privacy notes

[简体中文](PRIVACY.md) · [Back to Photo Culler](README.en.md)

Photo Culler runs folder review, sharpness analysis, similarity checks and location grouping on your Mac. No developer account is required. The app sends no originals, previews, locations, album names or usage statistics to the developer. Its local service listens only on the loopback interface and uses a separate session for each launch.

- **Folders and cards.** The app reads images, videos and metadata from the location you choose. Saving assignments moves files. Queued files go to Trash by default when you confirm deletion. Permanent deletion cannot be undone.
- **Apple Photos.** Access requires permission. The app caches working copies locally and skips items that have not been downloaded by default. If you turn off the local-only option, photos and Live Photo content may download through Apple’s iCloud service. Album changes, favorites and deletions may sync across devices. Deletion requires system confirmation and moves items to Recently Deleted.
- **Maps.** Location grouping runs locally. Apple Maps may connect to the network to load the area being viewed. Photo Culler does not send photo coordinates to third-party place-name lookup services.
- **Local data.** The app stores source and destination paths, photo IDs, preferences, batch progress, activity and statistics under `~/Library/Application Support/PhotoCullerPublic/`. Previews and working copies are under `~/Library/Caches/PhotoCullerPublic/`. Settings lets you clear previews and old batches. Resetting statistics keeps project records. To remove these records and cached files, finish pending work, quit the app and remove the two app-specific directories. Unsynced decisions and activity cannot be recovered afterward.
