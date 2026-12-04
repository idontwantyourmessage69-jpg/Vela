# Save to Vela: saving YouTube audio with a-Shell + Shortcuts

Vela's **Watch → ⬇︎ Save to Phone** button runs an iPhone shortcut called **Save to Vela**.
The shortcut uses **a-Shell** (a free command-line app) to run **yt-dlp** (an open-source
downloader), saves the audio into Vela's folder, and jumps back to Listen, where the song shows up
with a clean title, artist and the video's thumbnail.

It saves YouTube's own AAC audio as `.m4a`: no conversion, no quality loss, and it plays everywhere on iOS.

> Downloading from YouTube is against its terms, and saving music you haven't bought is copyright
> infringement in most places. Keep it to things you're entitled to keep.

---

## Part 1 — set up a-Shell (once)

1. Install **a-Shell** from the App Store (the full app, not "a-Shell mini").
2. Open it and install yt-dlp:
   ```
   pip install yt-dlp
   ```
3. **Test that YouTube lets it in** (this is the one-minute check):
   ```
   yt-dlp -F "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
   ```
   You should get a table of formats including a line starting **`140  m4a  audio only`**.
   - If it says **"Sign in to confirm you're not a bot"**, switch to **Wi-Fi** and try again
     (mobile networks are shared by many people and get flagged). See Troubleshooting below.
4. **Give a-Shell access to Vela's folder:**
   ```
   pickFolder
   ```
   In the picker go to **On My iPhone › Vela** and tap **Open**. Then:
   ```
   showmarks
   ```
   The bookmark is named after the folder's real name, which is **`Documents`** (Files just
   *shows* it as "Vela"). Rename it so the commands below work:
   ```
   renamemark Documents Vela
   ```
   Run `showmarks` again: one line should now start with **`Vela`**.

   > Updating Vela from SideStore keeps this bookmark (and all your songs). Only deleting and
   > reinstalling Vela gives it a new folder; then redo this step.
5. **Try a real save:**
   ```
   jump Vela
   yt-dlp -f "140/bestaudio[ext=m4a]" --no-playlist -o "Music/%(uploader)s ~~ %(title)s [%(id)s].%(ext)s" "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
   ```
   Open Vela → Listen. The song should appear (pull down on the song list if not).

## Part 2 — build the shortcut (once)

1. Open **Shortcuts** → **+** (new shortcut). Name it exactly **`Save to Vela`**
   (Vela looks for this name).
2. Tap the **ⓘ / settings** for the shortcut:
   - turn on **Show in Share Sheet**,
   - set it to receive **URLs** and **Text**,
   - set "If there's no input" to **Get Clipboard** (handy for pasted links).
3. Add the a-Shell action **Execute Command** and type these three lines.
   Where it says `LINK`, delete that word and insert the **Shortcut Input** variable
   (tap the variable bar above the keyboard), keeping the quotes around it:
   ```
   jump Vela
   yt-dlp -f "140/bestaudio[ext=m4a]" --no-playlist -o "Music/%(uploader)s ~~ %(title)s [%(id)s].%(ext)s" "LINK"
   open vela://listen
   ```
4. If the action offers a choice of running **in the app** or **in an extension**, choose the
   **app**: yt-dlp needs full Python, which the lightweight extension doesn't have.
5. Done.

### Using it
- **In Vela:** open a video in Watch → tap **⬇︎ Save to Phone** in the toolbar. Shortcuts runs, a-Shell downloads
  (a few seconds for a normal song), then Vela reopens on Listen with the new song.
- **From the YouTube app or Safari:** Share → **Save to Vela**.
- **Whole playlists and albums:** open a playlist (or a video playing from one) in Watch and tap
  **⬇︎ Save to Phone** → **Whole Playlist / Album**. The same shortcut downloads every song in it,
  one after another (no changes needed: a playlist link always downloads the full list). Then use
  ⚙ → **Fill In Missing Details Now** in Listen, or let automatic details tag them as they arrive.

Saved songs live in **Files › On My iPhone › Vela › Music**, play offline, and work with the visualizer,
likes, playlists and Edit Info like any other song.

---

## Keeping it working

YouTube changes things now and then. When saving stops working, update yt-dlp in a-Shell:
```
pip install -U yt-dlp
```

## Want .mp3 instead?

`.m4a` is better (smaller, no re-encoding). If you need MP3 anyway, install ffmpeg once with
`pkg install ffmpeg`, then use this middle line in the shortcut instead:
```
yt-dlp -f bestaudio -x --audio-format mp3 --no-playlist -o "Music/%(uploader)s ~~ %(title)s [%(id)s].%(ext)s" "LINK"
```

## Troubleshooting

| What you see | What to do |
|---|---|
| "Sign in to confirm you're not a bot" | Try on Wi-Fi. Update yt-dlp (`pip install -U yt-dlp`). Some networks stay flagged for a while. |
| `jump: ... not found` / no such bookmark | Run `showmarks`. If the Vela folder is listed as `Documents`, run `renamemark Documents Vela`. Otherwise redo `pickFolder`. |
| "Requested format is not available" | Use `-f bestaudio` instead of `-f "140/bestaudio[ext=m4a]"` (may give a format iOS can't play; tell me what extension you get). |
| Warnings about a missing JavaScript runtime | Usually harmless: yt-dlp falls back to formats that don't need one. If no audio formats are listed, tell me. |
| Shortcut opens a-Shell but nothing runs | Make sure the action runs **in the app**, and that the first line is `jump Vela`. |
| Song doesn't appear in Listen | Pull down on the Songs list to refresh, and check Files › On My iPhone › Vela › Music. |
