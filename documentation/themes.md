# Themes & Chat Backgrounds

Themes change the app's colors, icons, map markers, and (optionally) chat backgrounds. Everything here is stored on this device only; nothing is sent to the radio or the mesh.

## How to Access

**Settings → App Settings → Appearance → Color theme** opens the Themes screen. The tile's subtitle shows the theme in use ("MeshCore" for the standard theme), with a color swatch when a custom or preset theme is active.

## Light / Dark and Color Theme

Appearance has two related controls:

- **Theme** (System / Light / Dark): the brightness of the standard MeshCore theme.
- **Color theme**: the standard MeshCore theme, a built-in preset, or one of your own.

A custom or preset theme sets its own brightness (a dark background makes a dark theme), so while one is active, none of the System / Light / Dark buttons is selected. Tapping one of them goes back to the standard MeshCore theme in that mode.

On web, the loading screen follows the browser's light or dark setting, not these controls, because the page cannot read the app's theme before the app starts. The browser bar, or the installed app's title bar, keeps that color while the app runs.

## Themes Screen

The screen has three sections. Tap a theme to use it right away; the active theme is marked as selected.

### My themes

Themes you created or imported. Each has a menu with **Edit**, **Copy theme code**, **Export to file**, and **Delete**. Deleting the active theme returns to the standard theme.

### Built-in

- **MeshCore**: the standard colors, following the Light / Dark setting.
- Presets: Forest, Ocean, Ember, Grape, High Contrast, Paper, Mint, and Sky.

Preset menus offer **Customize a copy** (opens the editor on a copy under "My themes") and **Copy theme code**. Presets themselves can't be edited.

On web, JPEG XL pictures in themes made on other devices show only in browsers that can display JPEG XL, such as Chrome 155, Firefox 158 and Safari 17 or later. Other browsers, such as Edge, show the default icons and no background picture.

## Creating and Editing a Theme

Tap **Create theme** (or **Edit** / **Customize a copy**) to open the editor. A live preview shows chat bubbles and a switch in the new colors.

- **Name** (required)
- **Background**: the main background color. A dark background makes a dark theme. Surfaces, text, and bubbles are derived from it.
- **Accent**: buttons, highlights, and your own chat bubbles. A warning appears when the accent is hard to see on the background.
- Colors can be chosen from swatches or entered as a hex color.
- **Chat background**: none, a color, or a picture, with a fade slider. It is shown in chats that have no background of their own. Turn on **Use in every chat** to also replace backgrounds set on individual chats.
- **Icons**: swap the Contacts, Channels, and Map tab icons, the send button, the Settings icon, and the Repeater, Room, and Sensor avatars. Tap an icon to choose another named icon or **Use a picture** from your gallery; **Use the default icon** resets it. Pictures are stored as lossless JPEG XL, or lossless WebP on web, where browsers can't create JPEG XL.
- **Map markers**: swap the map markers for chat nodes, repeaters, rooms, sensors, and your own position the same way.

**Save and use** saves the theme and makes it active.

## Sharing Themes

- **Copy theme code** copies a single theme as text. Share it any way you like; the recipient uses **Paste theme code** (Themes screen ⋮ menu) to add it.
- **Export to file** (one theme) and **Export my themes** (all of yours, ⋮ menu) write a `.jsonl` file, one theme per line. On Android and iOS it opens the share sheet, on desktop a save dialog, and on web the file downloads.
- **Import from file** (⋮ menu) accepts `.jsonl`, `.json`, or `.txt`. Invalid lines are skipped, and themes identical to one you already have aren't added twice.

Imported themes appear under "My themes"; importing doesn't switch to them.

## Map

The map follows the active theme: panels, accent color, a tint over the map tiles, and the theme's map markers. See [Map & Location](map-and-location.md).

## Chat Backgrounds

Each direct chat and channel can have its own background. Open the chat, then **⋮ → Chat background**:

- **None**, one of 12 colors, or **Picture** (**Choose a picture** from your gallery).
- **Fade** (10–90%) blends the background toward the theme's surface color so messages stay readable.

Changes apply live behind the sheet and affect only that chat. If the active theme has **Use in every chat** on, the sheet says so, and the theme's background is shown until you turn that option off in the theme.

Backgrounds are tied to the channel or contact, not the radio, so they follow the chat if you connect a different radio. Pictures are re-encoded as JPEG XL. On web they are re-encoded as WebP, because browsers can't create JPEG XL, and kept in browser storage.
