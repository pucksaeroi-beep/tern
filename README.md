<div align="center">

<img src="docs/logo.png" width="128" height="128" alt="Tern icon" />

# Tern

**A light, native Mac browser with Edge-style vertical tabs and AI built in.**
Tern runs on WebKit, the engine that ships with macOS, so there's no bundled Chromium. It adds what you'd otherwise install extensions for: screen, tab and scroll recording, full-page screenshots, Markdown export, a password manager with an authenticator, a chat panel that talks to the page through Claude Code, and an MCP server that lets AI drive the browser without using many tokens.

[![macOS](https://img.shields.io/badge/macOS-11.3%2B%20Apple%20Silicon-black?logo=apple)](#%EF%B8%8F-download)
[![Swift](https://img.shields.io/badge/Swift-AppKit%20%2B%20WebKit-F05138?logo=swift&logoColor=white)](https://developer.apple.com/documentation/webkit)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![MCP](https://img.shields.io/badge/MCP-Streamable%20HTTP-a855f7)](#-ai-access-mcp)

<a href="https://github.com/pucksaeroi-beep/tern/releases/latest/download/Tern-mac-arm64.dmg"><img src="https://img.shields.io/badge/Download_for_macOS-1690d0?style=for-the-badge&logo=apple&logoColor=white" height="44" alt="Download for macOS" /></a>

[Download](#%EF%B8%8F-download) · [Why Tern?](#why-tern) · [Features](#-features) · [AI access (MCP)](#-ai-access-mcp) · [Shortcuts](#%EF%B8%8F-shortcuts) · [Install from source](#-install-from-source) · [Where data lives](#-where-data-lives) · [ภาษาไทย](#-ภาษาไทย)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/hero-dark.png" />
  <img src="docs/screenshots/hero.png" alt="Tern with vertical tabs, the favorites bar and the Agent panel summarizing a page" width="900" />
</picture>

</div>

## ⬇️ Download

1. Download **[Tern-mac-arm64.dmg](https://github.com/pucksaeroi-beep/tern/releases/latest/download/Tern-mac-arm64.dmg)** (Apple Silicon, macOS 11.3 or later).
2. Open it and drag **Tern** into **Applications**.
3. The app is not notarized, so the first time you open it macOS says it can't check it. Open **System Settings → Privacy & Security** and click **Open Anyway**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Tern.app
   ```
4. Optional: to use the Agent panel, install [Claude Code](https://claude.com/claude-code) and run `claude` once to sign in.

> **Company sites with their own certificate.** An internal site (say a self-hosted Git server) signed by a company CA that macOS doesn't trust shows “Can't open this page”. If you know the site, click **Visit … anyway** under *Try again*, as in Safari. Tern remembers that exact certificate, shows ⚠︎ instead of the lock in the address bar, and asks again if the site's certificate changes. Installing the company CA in Keychain Access also works.

## Why Tern?

Edge has the best vertical tabs, but it's Chromium: a large app that uses more memory with every tab. Tern keeps the parts of Edge you use every day and runs on the WebKit already built into macOS:

- **Light.** The app is under 3 MB. Tabs restored from last time don't load until you open them, background tabs **sleep** after 30 minutes, and tabs you haven't looked at for **8 hours close themselves** (you can reopen them). With four sites loaded, Tern and all its WebKit processes use about 420 MB (RSS).
- **Built in, not bolted on.** Recording, full-page capture, Markdown export, passwords and 2FA codes are part of the app. No extensions to install or keep up to date.
- **Made for AI.** A side panel chats with the page through your Claude Code login. A permissioned MCP server lets Claude Code read and drive tabs using compact Markdown and element lists, which cost far fewer tokens than screenshots.

## ✨ Features

### Vertical tabs and favorites
- **Edge-style layout**: tabs, toolbar and favorites share one translucent surface, and the page sits on a rounded card. The current tab is a raised card. Press and drag any toolbar button to move the window; a plain click still clicks it.
- **Vertical tabs**: **+** right under the last tab opens a new one; drag to reorder, pin, duplicate, move to a new window. **⌥⌘S** collapses them to icons. Like Edge, pointing at the collapsed strip slides the full tab list open over the page and it closes when you move away (turn off in Settings → Tabs to open it only with the button; then pointing at an icon shows the page title and site). Drag the edge to resize.
- A **favorites bar** with folders. **⌘D** or the star adds the current page and opens a small panel to rename it and **choose its folder**, sub-folders included (or make a new folder inside the one you picked); the next favorite goes to the same folder. **Drag** bar items to sort them, or drop one on a folder to move it in. Links and tabs dropped on the bar become favorites. **Manage Favorites… (⌥⌘B)** shows every folder as a tree you can drag to sort, inside folders too. **Import from Microsoft Edge** reads your Edge favorites directly.
- **Google** is the default search, with suggestions from open tabs, favorites and history.
- **New windows** and **private windows** (**⇧⌘N**). Sign-in popups open as small windows, as they do in other browsers.

<p align="center"><img src="docs/screenshots/newtab.png" alt="New tab page with vertical tabs and favorites" width="900" /></p>

### Tabs that clean up after themselves
- **Sleeping tabs** free their memory after 30 minutes in the background.
- **Auto-close after 8 hours unseen.** Pinned tabs and tabs that are playing sound or recording are never closed. A bar offers **Reopen**, and the tabs are also kept in History → Recently Closed.
- Both times can be changed in Settings → Tabs. Your tabs come back on the next launch.

<p align="center"><img src="docs/screenshots/collapsed.png" alt="Collapsed tabs and the save-password bar" width="900" /></p>

### Faster pages, less clutter
- **Ad and tracker blocker**, on by default. A short built-in list of ad networks and trackers is compiled by WebKit itself, so nothing slows down. Only requests to *other* companies are blocked; sign-in with Google or Facebook and captchas keep working. Click the **lock** in the address bar to see how much was blocked and to switch it off for a site. YouTube and the consoles where you manage ads are left alone, so ads inside YouTube videos are not removed.
- **Reader view** (**⌥⌘R**, or the page button in an article's address bar): just the text and pictures, with your text size and light, sepia or dark colors.
- **Downloads** (**⌥⌘L**, or the arrow in the toolbar): the list opens by itself when a download starts, with size, speed and time left, and the toolbar button fills up as a ring. **Click a file to show it in Finder**; cancel or try again from the same list. It is kept after a restart, except for private windows.
- **Task Manager** (**⌥⌘T**): memory and CPU of every tab, with **Sleep Tab** and **Free Memory Now**.

### Two pages at once, and everything one shortcut away
- **Split view** (**⌃⌘S**, or right-click a tab → Show Beside Current Tab): two tabs side by side. Click a page to make the toolbar, find and the agent follow it; drag the middle to resize, double-click it for equal halves. Pairs come back after a restart.
- **Quick Switcher** (**⇧⌘K**): type a few letters to jump to an open tab, a favorite, a page from history or any menu command.
- **Mute a tab** by clicking its speaker (**⌃⌘M** for the current tab), and float a video over other apps with **Picture in Picture** (**⌃⌘P**).

<img src="docs/screenshots/split.png" alt="Two pages side by side in split view" width="900" />

<img src="docs/screenshots/switcher.png" alt="The Quick Switcher finding tabs, favorites and commands" width="900" />

### Passwords and authenticator
- **Save passwords** when you sign in, including two-step logins. Tern **fills them in** next time and can **suggest a strong password** on sign-up forms.
- A built-in **authenticator** for TOTP 2FA codes, **two clicks from any page**: click the shield in the toolbar (or press ⌥⌘O), then click a code. It's copied, and filled in when the page asks for one. Accounts for the current site come first. Add an account by scanning the QR code on the current page or from an image, or by pasting a setup key or `otpauth://` link. Codes fill in on the site.
- **Import** passwords from an Edge, Chrome, Firefox or Safari CSV (Safari's file brings 2FA codes too). Showing a password requires Touch ID.
- Everything is encrypted with AES-GCM on your Mac, the key is kept in your Keychain, and none of it is ever shared with AI.

<p align="center"><img src="docs/screenshots/passwords.png" alt="Saved passwords" width="520" />&nbsp;&nbsp;<img src="docs/screenshots/codes.png" alt="Quick authenticator codes" width="300" /></p>

### Capture and record
| | |
|---|---|
| **⌥⌘4** | Screenshot of the visible area (also copied to the clipboard) |
| **⌥⌘5** | **Full-page screenshot**: scrolls and stitches the page, hides sticky headers |
| **⌥⌘6** | **Record this tab** to MP4 at 30 fps (no permission needed) |
| **⌥⌘7** | **Scroll record**: a smooth top-to-bottom video of the page that stops by itself |
| **⌥⌘8** | **Record the full screen**, with clicks and optional microphone |

### Export as Markdown
**⇧⌘E** saves the page as `.md`. It takes the main article (via Readability), keeps tables, code and links, and adds front matter. **⌥⇧⌘C** copies the same Markdown to the clipboard.

<p align="center"><img src="docs/screenshots/guide.png" alt="The built-in guide (Thai and English)" width="900" /></p>

### Agent: chat with the page, or let it do the work
- **⇧⌘A** or the ✦ button opens a chat about the current page: summarize, translate, explain, compare.
- **Do on page** (⌘↩): type only *what* you want, like “find embedding models”, and the AI uses this tab itself: the site's search, filters, menus and links. Then it reports back with links and a table.
- **🎯 Point**: click the target button, then any element on the page. The AI gets its role, text, `ref` and a CSS selector, so you can say “click this to log in”.
- **🖱 Mouse & keyboard mode** (the mouse button under the chat box, off by default): for pages where clicking by element doesn't work, like games, image grids, canvas, maps, rich editors and iframes. The AI looks at a screenshot (with a coordinate grid), clicks, drags and scrolls at x,y, and types with real key presses. The page gets real, trusted events. Your own pointer never moves, and macOS asks for no permission, because the events go only to Tern's page. Turn it off again when you don't need it. It can zoom into part of the page for a sharp look, click many spots in one go (for timed games), and press and hold a button while it looks (e.g. "show answer while held").
- **📄 Instructions** (button at the top of the agent panel): your own rules for the AI, for every site (e.g. "reply in Thai") or for just the site you are on (its rules and tricks, sent with every message there). A green dot shows that this site has notes. "Write site notes from this chat" asks the AI to sum up what it learned so you can paste it in.
- **Resizable**: drag the panel's left edge, or double-click it to switch to a wide panel. Tables scroll inside their own frame, with “Widen panel” and “Copy table” (pastes into a spreadsheet).
- **History** 🕘 keeps every chat (not private windows); open one to carry on where you left off.
- **Export .md**: save the whole chat, or one answer, as Markdown in Downloads.
- **Real models**: the menu shows the model behind each alias (Opus 5.5, Sonnet 5.5…). “Check which models work” asks each one a one-word question and marks the ones your account can't use. Each answer shows which model wrote it.
- It runs on your **Claude Code CLI login** (the same way as [Kestrel](https://github.com/pucksaeroi-beep/kestrel)), so it needs no API key. Each message is one `claude -p` turn that resumes the same Claude Code session, so Claude Code's auto-compact works as usual.
- **Claude Code commands**: type `/` for the list. `/compact`, `/context`, `/usage`, `/mcp` and the others run in this chat's session; `/clear` starts a new chat. Under each answer, **“32k / 1M context”** shows how full the context window is now.
- **⌘ Continue in Terminal** (button at the top): opens this chat's session in Terminal with `claude --resume`, with Tern's tools and the same folders. When you come back to Tern, what was said in Terminal shows up in the panel, so it stays one chat.
- **📁 Your code as context**: paste or drop a folder (or file) path into the chat, or press the folder button and pick folders or single files (📄 — only that file is shared, not the folder around it). The AI may then read them with Claude Code's Read / Glob / Grep for the rest of the chat. When it has no access it says how to share, instead of a flat "can't". **Settings → Agent → Files & terminal** also lets it edit files there, or edit and run terminal commands.
- **More MCP servers**: Settings → Agent can give the agent your Claude Code MCP servers (`~/.claude.json`, e.g. filesystem) and servers you list in `servers.json` (stdio or http, the same format as Claude Code). **Add Pelican** connects [Pelican](https://github.com/pucksaeroi-beep/pelican)'s database MCP server with its token.
- **Code editors**: `type` pastes into Monaco, CodeMirror and Ace editors (e.g. GitLab's new-file editor), so copied code keeps its indentation.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/agent-do-dark.png" /><img src="docs/screenshots/agent-do.png" alt="Agent panel: Do on page finds models with the site's own search and answers with a table" width="900" /></picture></p>

### ⚡ Automation scripts

Ask in plain words: *“this site logs me out every 15 minutes — write a script that signs me in again”*. The AI looks at the page, writes a short script and saves it in **⚡ Scripts**, switched **off**. You read it, press **Run now** to try it, and switch it on.

- **When it runs:** on each page load of the site, every N minutes on its open tabs, or only when you press Run.
- **Where it runs:** in Tern's isolated script world, with small helpers (`tern.click`, `tern.type`, `tern.waitFor`, `tern.fillLogin()`…).
- **Passwords:** `tern.fillLogin()` fills the password saved in Tern's vault, so neither the script nor the AI ever sees it.
- **Tabs stay awake:** tabs that a switched-on script needs don't go to sleep.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/agent-scripts-dark.png" /><img src="docs/screenshots/agent-scripts.png" alt="Automation scripts list" width="520" /></picture></p>

## 🤖 AI access (MCP)

Tern has its own MCP server (Streamable HTTP on `127.0.0.1`). It's **off by default**. To turn it on:

1. Open **Settings → AI & MCP** and tick **Let AI clients use Tern**.
2. Click **Copy Claude Code command** and paste it into Terminal:
   ```bash
   claude mcp add --transport http tern http://127.0.0.1:7434/mcp --header "Authorization: Bearer <token>"
   ```
   Other clients can use **Copy JSON config** instead.

<p align="center"><img src="docs/screenshots/settings-ai.png" alt="AI & MCP settings" width="640" /></p>

The tools come in three levels:

| Level | Tools |
|---|---|
| Read | `tabs_list`, `page_read`, `page_snapshot`, `page_find`, `page_extract` (lists and prices as JSON, by CSS selector), `page_requests` (what the page loaded and how long it took), `screenshot`, `history_search`, `favorites_list` |
| Read & control | Everything in Read, plus `tab_open`, `tab_select`, `tab_close`, `navigate`, `click`, `type`, `fill_form` (many fields in one call), `select_option`, `press_key`, `scroll`, `wait_for` (text, element, gone, address), `export_markdown`, `handle_dialog` (answers a page's alert / confirm / prompt — the page is paused until then, and other tools say so instead of hanging), `upload_file` (puts a local video/image/audio/pdf into an upload field without the file dialog; hidden files and other types are refused) |
| Mouse & keyboard (opt-in) | `mouse_click` (also `points` for many clicks, `hold_ms` to press and hold), `mouse_move`, `mouse_drag`, `mouse_scroll`, `keyboard_type`. With it on, `click` / `type` / `press_key` also send real events. `screenshot` can zoom with `region` or `ref` |
| Script (opt-in) | `run_js` |

**Built to use few tokens.**
- `page_read` returns the article as lean Markdown, without images, citation marks or same-page links. Long pages come in pages via `offset`. It also includes the text inside the page's frames, cross-origin ones too (an Excel or Word document on SharePoint, the formula bar of Excel for the web).
- `page_snapshot` lists one control per line, such as `e12 button "Sign in"`, so a click is `click {ref:"e12"}`.
- Actions report only what changed (`→ t7 now at: …`). Screenshots are scaled-down JPEGs, and you only need them when layout matters.

**Works with no one at the Mac.** Pages keep running while the Mac is locked or Tern is behind other windows, so bot checks finish and screenshots are current. `type` pastes into rich-text boxes (TikTok captions, post composers) so the site really gets the text. Real clicks go through see-through layers lying over a button.

**Safe by default.**
- Every client needs the bearer token.
- Private windows are invisible to AI, and passwords are never exposed.
- **Ask me before every action** shows Allow / Deny for anything that isn't a read.
- **Recent AI activity** lists every call.

## ⌨️ Shortcuts

| Keys | Action | Keys | Action |
|---|---|---|---|
| ⌘T / ⌘W | New / close tab | ⇧⌘T | Reopen closed tab |
| ⌘N / ⇧⌘N | New window / private window | ⌘L | Address bar |
| ⌃Tab · ⌘1…9 | Next tab · go to tab | ⌥⌘S | Collapse tabs |
| ⌘D · ⇧⌘B | Favorite · favorites bar | ⌘Y | History |
| ⌘F · ⌘G | Find (highlights every match, also across styled parts of a name, on sites that block text selection, e.g. Jenkins) · next match | ⌘+ ⌘− ⌘0 | Zoom (remembered per site) |
| ⇧⌘A | Agent panel | ⇧⌘E · ⌥⇧⌘C | Export / copy Markdown |
| ⌥⌘4 · ⌥⌘5 | Screenshot · full page | ⌥⌘6 · ⌥⌘7 · ⌥⌘8 | Record tab · scroll · screen |
| ⇧⌘K | Quick Switcher | ⌃⌘S | Split view |
| ⌥⌘R | Reader view | ⌥⌘T | Task Manager |
| ⌃⌘M | Mute tab | ⌃⌘P | Picture in Picture |
| ⌥⌘P · ⌥⌘O | Passwords · authenticator codes | ⌥⌘I | Web Inspector |
| ⌥⌘L | Downloads | | |

The in-app **Guide** (Help → Tern Guide) explains every feature in Thai and English.

## 📦 Install from source

You only need the Xcode Command Line Tools (`xcode-select --install`). No Xcode project and no npm.

```bash
git clone https://github.com/pucksaeroi-beep/tern.git
cd tern
make test      # unit tests: TOTP (RFC 6238), vault crypto, CSV import, address parsing, tab policy, MCP over HTTP
make run       # build .build/Tern.app and run it
make demo      # run with demo favorites, tabs, passwords and codes in a throwaway profile
make install   # copy to /Applications
```

`make release` builds the app, signs it ad-hoc, creates the DMG and uploads it to a GitHub release.

## 💾 Where data lives

| What | Where |
|---|---|
| Settings, favorites, open tabs | `~/Library/Application Support/Tern/*.json` |
| History | `~/Library/Application Support/Tern/history.sqlite` |
| Passwords and 2FA secrets | `~/Library/Application Support/Tern/vault.bin`, encrypted with AES-GCM; the key is in the login Keychain (“Tern Vault Key”) |
| Cookies, cache, site data | WebKit's data store for Tern (private windows keep nothing) |
| Recordings and screenshots | `~/Movies/Tern` (changeable) |
| Agent chats, automation scripts | `~/Library/Application Support/Tern/agent/history/*.json`, `scripts.json` |

| Certificate exceptions (“Visit … anyway”) | `defaults read local.tern.app certExceptions` (host → certificate SHA-256); `defaults delete local.tern.app certExceptions` removes them |

Nothing is uploaded anywhere. The Agent sends the page you're chatting about to Claude through your own Claude Code login.

## 🧱 Project structure

```
Sources/Core/         Pure logic, shared with the tests
  TOTP.swift          Base32, HOTP/TOTP, otpauth:// links
  Address.swift       Address bar → URL or search, search engines, host matching
  Models.swift        Settings, tabs policy, favorites (+ Edge import), vault + AES-GCM, CSV
  AgentCore.swift     Chat history + Markdown export, model names, automation script rules
  Blocker.swift       Ad and tracker list → WebKit content rules
  Chrome.swift        Window sizes, tab list changes      Fuzzy.swift   Quick Switcher matching, split widths
  MCP.swift           Tool catalog, JSON-RPC dispatcher, tiny HTTP server (Network.framework)
Sources/App/          AppKit app
  App.swift           Windows, menus, session, sleep/auto-close timer, MCP lifecycle
  Browser.swift       Window layout, tabs, toolbar actions, infobars
  Tab.swift           WKWebView per tab (lazy), navigation/UI delegates, password capture
  Sidebar.swift       Vertical tabs        Toolbar.swift   Address bar + suggestions
  Bars.swift          Favorites bar (drag to sort), infobar, find bar (CSS highlights)
  FavoritesUI.swift   Star popover (folder picker), Manage Favorites window
  Capture.swift       Screenshots, full-page stitching, tab/scroll recorder (AVAssetWriter), screen recorder
  Agent.swift         Agent panel (resize, history, export, pointing, folders, Terminal) + `claude -p` runner (stream-json)
  AgentServers.swift  Extra MCP servers for the agent (Claude Code config, servers.json, Pelican)
  Scripts.swift       Automation scripts: storage, schedule, run in pages
  Automation.swift    MCP tool implementations
  Input.swift         Mouse & keyboard mode: real mouse, wheel and key events into a tab, screenshot grid
  Windows.swift       Settings, Passwords & Authenticator
  Shield.swift        Ad blocker, site panel (the lock)    Switcher.swift   Quick Switcher (⇧⌘K)
  Downloads.swift     Downloads: progress ring, list, Show in Finder
  Tasks.swift         Task Manager (memory and CPU per tab)
  Bench.swift         Speed measurements (`make bench`)
  Codes.swift         Quick authenticator popover (toolbar shield, ⌥⌘O)
  Web.swift           Shared WebKit setup, isolated script world, tern:// pages
Resources/web/        content.js (page helper), new tab, history, guide, agent UI, vendor libs
Tests/main.swift      Test runner (`make test`)
```

## 📄 License

[MIT](LICENSE). Vendored libraries keep their own licenses: Readability.js (Apache-2.0), Turndown and turndown-plugin-gfm (MIT), marked (MIT), and DOMPurify (Apache-2.0 / MPL-2.0).

---

## 🇹🇭 ภาษาไทย

**Tern** คือเบราว์เซอร์สำหรับ Mac ที่ใช้ **WebKit** (engine เดียวกับ Safari ที่มากับ macOS) จึงเบากว่า Chrome และ Edge ที่ต้องแบก Chromium มาทั้งตัว Tern มีแท็บแนวตั้งและ favorites แบบ Edge และมีฟีเจอร์ที่ปกติต้องลง extension เพิ่มมาให้ในตัว

- **หน้าตาแบบ Edge**: แท็บ แถบเครื่องมือ และ favorites อยู่บนพื้นโปร่งแสงผืนเดียวกัน หน้าเว็บอยู่บนการ์ดมุมโค้ง และแท็บที่เลือกอยู่จะยกขึ้นเป็นการ์ด กดปุ่มบนแถบเครื่องมือค้างแล้วลากเพื่อย้ายหน้าต่างได้
- **แท็บแนวตั้ง**: ปุ่ม **+** ใต้แท็บสุดท้ายเปิดแท็บใหม่, ลากเพื่อสลับลำดับ, Pin ได้, ย่อเหลือแค่ไอคอนด้วย ⌥⌘S และเหมือน Edge คือเอาเมาส์ชี้ที่แถบแท็บที่ย่ออยู่ จะกางรายการแท็บเต็มๆ ทับหน้าเว็บ ขยับเมาส์ออกก็หุบเอง (ปิดได้ใน Settings → Tabs เพื่อให้กางด้วยปุ่มเท่านั้น แล้วชี้ที่ไอคอนจะเห็นชื่อหน้าและชื่อเว็บแทน)
- **Favorites bar** (⌘D) และ **Import from Microsoft Edge** กดรูปดาวแล้ว**เลือกโฟลเดอร์**ที่จะเก็บได้ รวมถึงโฟลเดอร์ย่อย (หรือสร้างโฟลเดอร์ใหม่ไว้ในโฟลเดอร์ที่เลือกอยู่) **ลาก**ปุ่มบน bar เพื่อเรียงใหม่ หรือลากไปวางบนโฟลเดอร์เพื่อย้ายเข้าไป และ **Manage Favorites… (⌥⌘B)** เรียงของในโฟลเดอร์ได้ด้วย
- **ค้นหาในหน้า (⌘F)** ไฮไลต์ทุกคำที่เจอ ใช้ได้กับเว็บที่ห้ามเลือกข้อความหรือแก้ฟังก์ชันค้นหาของเบราว์เซอร์ (เช่น Jenkins)
- **Google** เป็นเครื่องมือค้นหาเริ่มต้น
- **หน้าต่างใหม่** และ **หน้าต่าง Private** ใช้ได้ตามปกติ
- **บล็อกโฆษณาและ tracker** เปิดไว้ให้แล้ว หน้าเว็บโหลดน้อยลง ล็อกอินด้วย Google / Facebook และ captcha ยังใช้ได้ กด**รูปแม่กุญแจ**ใน address bar เพื่อดูจำนวนที่บล็อก หรือปิดเฉพาะเว็บนั้น (ไม่ได้ตัดโฆษณาในวิดีโอ YouTube)
- **แบ่งจอสองแท็บ** (⌃⌘S หรือคลิกขวาที่แท็บ → Show Beside Current Tab) ลากเส้นกลางเพื่อปรับขนาด
- **Quick Switcher** (⇧⌘K) พิมพ์ไม่กี่ตัวอักษรเพื่อไปที่แท็บ, favorite, ประวัติ หรือสั่งคำสั่งในเมนู
- **โหมดอ่าน** (⌥⌘R) เหลือแค่เนื้อหา ปรับขนาดตัวอักษรและสีพื้นได้
- **รายการดาวน์โหลด** (⌥⌘L หรือปุ่มลูกศรบนแถบเครื่องมือ) เปิดขึ้นเองเมื่อเริ่มโหลด เห็นขนาด ความเร็ว และเวลาที่เหลือ **คลิกที่ไฟล์เพื่อเปิดใน Finder ทันที** ยกเลิกหรือลองใหม่ได้ และรายการยังอยู่หลังปิดเปิดแอป
- **เครื่องมือใหม่สำหรับ AI**: กรอกฟอร์มหลายช่องในครั้งเดียว (`fill_form`) ดึงรายการหรือราคาออกมาเป็น JSON (`page_extract`) รอจนข้อความหรือปุ่มขึ้น หายไป หรือเปลี่ยนหน้า (`wait_for`) และดูว่าหน้าเว็บโหลดอะไรบ้าง ช้าตรงไหน (`page_requests`)
- **Task Manager** (⌥⌘T) ดู RAM / CPU ของแต่ละแท็บ พร้อมปุ่ม Free Memory Now
- **ปิดเสียงแท็บ** โดยคลิกรูปลำโพง (⌃⌘M) และ **วิดีโอลอย** Picture in Picture (⌃⌘P)
- **แท็บหลับอัตโนมัติ** เมื่ออยู่เบื้องหลังเกิน 30 นาที เพื่อคืน RAM
- **ปิดแท็บเองถ้าไม่ได้เปิดดูเกิน 8 ชม.** ยกเว้นแท็บที่ Pin, กำลังเล่นเสียง หรือกำลังอัด จะมีแถบแจ้งพร้อมปุ่ม Reopen
- **จับภาพและอัดวิดีโอในตัว**:
  - screenshot ส่วนที่เห็น (⌥⌘4)
  - screenshot ทั้งหน้าแบบเลื่อนต่อภาพให้เอง (⌥⌘5)
  - อัดวิดีโอแท็บ (⌥⌘6)
  - **Scroll record** อัดวิดีโอขณะเลื่อนหน้าจากบนลงล่างให้เอง (⌥⌘7)
  - อัดทั้งจอ (⌥⌘8)
- **Export หน้าเว็บเป็น .md** (⇧⌘E) ดึงเฉพาะเนื้อหาหลัก โดยตาราง โค้ด และลิงก์ยังอยู่ครบ
- **รหัสผ่าน**: บันทึกและกรอกให้อัตโนมัติ, สร้างรหัสที่แข็งแรงให้, import CSV จาก Edge ได้ ข้อมูลเข้ารหัสไว้ในเครื่องและไม่ถูกส่งให้ AI
- **Authenticator (2FA)**: โค้ด 6 หลักที่เปลี่ยนทุก 30 วินาที ใช้แค่ 2 คลิก คือกดไอคอนโล่บนแถบเครื่องมือ (หรือ ⌥⌘O) แล้วคลิกที่โค้ด โค้ดจะถูกคัดลอกพร้อม paste และถ้าหน้าเว็บกำลังขอโค้ด Tern จะกรอกให้เลย บัญชีของเว็บที่เปิดอยู่จะขึ้นก่อน เพิ่มบัญชีได้ด้วยการสแกน QR จากหน้าเว็บ
- **Agent (⇧⌘A)**: แชทกับหน้าที่เปิดอยู่ โดยใช้ Claude Code ที่ล็อกอินไว้แล้วแบบเดียวกับ Kestrel จึงไม่ต้องใส่ API key และส่งเนื้อหาหน้าแค่ครั้งเดียวเพื่อประหยัด token
  - **Do on page**: พิมพ์แค่ว่าอยากได้อะไร เช่น “หา model embeddings” แล้ว AI จะใช้แท็บนี้ค้นและกดเองจนได้คำตอบ
  - **🎯 ชี้ element**: กดปุ่มเป้าแล้วคลิกอะไรก็ได้บนหน้า AI จะรู้ว่าหมายถึงปุ่มไหน เช่น “กดอันนี้เพื่อ login”
  - **🖱 โหมดเมาส์และคีย์บอร์ด** (ปุ่มรูปเมาส์ใต้ช่องแชท ปิดไว้เป็นค่าเริ่มต้น): เปิดเมื่อ AI กดอะไรไม่ได้ เช่น เกม, ช่องรูปภาพ, canvas, แผนที่, ช่องพิมพ์แบบ Gemini หรือของใน iframe AI จะดูภาพหน้าจอ (มีเส้นตารางบอกพิกัด) แล้วคลิก ลาก หรือเลื่อนที่ตำแหน่ง x,y และพิมพ์ด้วยการกดปุ่มจริง เมาส์จริงของคุณไม่ขยับ และไม่ต้องขอสิทธิ์ Accessibility ใช้เสร็จก็ปิดได้ AI ซูมดูบางส่วนของหน้าให้ชัดได้ คลิกหลายจุดในครั้งเดียว (เกมที่จับเวลา) และกดปุ่มค้างไว้พร้อมดูหน้าจอได้ (เช่น ปุ่ม Show Answer ที่ต้องกดค้าง)
  - **📄 Instructions** (ปุ่มด้านบนของแผง Agent): เขียนคำสั่งของคุณเองให้ AI ได้ ทั้งแบบใช้กับทุกเว็บ (เช่น "ตอบเป็นภาษาไทย") และเฉพาะเว็บที่เปิดอยู่ (กติกาและเคล็ดลับของเว็บนั้น ส่งไปกับทุกข้อความบนเว็บนั้น) ถ้าเว็บนี้มีโน้ตจะมีจุดสีเขียวที่ปุ่ม และปุ่ม "Write site notes from this chat" ให้ AI สรุปสิ่งที่เรียนรู้จากแชทนี้ไว้วางเป็นโน้ตได้
  - ลากขอบซ้ายเพื่อขยายแผงได้ (ดับเบิลคลิกเพื่อสลับเป็นแบบกว้าง) ตารางเลื่อนซ้ายขวาได้ในกรอบของตัวเอง
  - มี History เก็บทุกแชท, Export เป็น .md ได้ทั้งแชทหรือทีละคำตอบ
  - เมนู model แสดงรุ่นจริง (Opus 5.5, Sonnet 5.5…) และเช็คได้ว่าบัญชีใช้รุ่นไหนได้บ้าง
  - ทำงานผ่าน `claude` CLI ทุกข้อความต่อ session เดิมของ Claude Code จึง auto-compact ตามปกติ พิมพ์ `/` เพื่อดูคำสั่ง (`/compact`, `/context`, `/usage`, `/mcp` …) และใต้คำตอบจะบอกว่าใช้ context ไปเท่าไหร่ เช่น “32k / 1M context”
  - ปุ่ม **Continue in Terminal** เปิดแชทนี้ต่อใน Terminal ด้วย `claude --resume` กลับมาที่ Tern แล้วข้อความที่คุยใน Terminal จะขึ้นในแผงด้วย เป็นแชทเดียวกัน
  - **📁 ให้ AI อ่านโค้ดในเครื่อง**: วาง path ของโฟลเดอร์หรือไฟล์ลงในแชท (หรือลากโฟลเดอร์มาวาง หรือกดปุ่มรูปโฟลเดอร์) AI จะอ่านโฟลเดอร์นั้นได้ตลอดแชท ถ้าจะให้แก้ไฟล์หรือรันคำสั่ง terminal ได้ด้วย ตั้งที่ Settings → Agent → Files & terminal
  - **ต่อ MCP อื่นได้**: Settings → Agent เลือกใช้ MCP ที่ตั้งไว้ใน Claude Code (`~/.claude.json` เช่น filesystem) หรือเพิ่มเองใน `servers.json` และปุ่ม **Add Pelican** ต่อฐานข้อมูลผ่าน Pelican ได้ทันที
  - ช่องเขียนโค้ดบนเว็บ (Monaco / CodeMirror / Ace เช่นหน้า New file ของ GitLab) AI วางโค้ดได้ตรงตามต้นฉบับ
- **⚡ Automation scripts**: ให้ AI เขียน script ให้ได้ เช่น “เว็บนี้ logout ทุก 15 นาที เขียน script ให้ login ใหม่อัตโนมัติ” script จะถูกบันทึกแบบปิดไว้ก่อน กด Run now เพื่อลอง แล้วเปิดสวิตช์ทิ้งไว้ได้ ส่วนรหัสผ่านใช้ที่ Tern บันทึกไว้ AI และ script จึงไม่เห็นรหัสผ่าน
- **MCP ในตัว** สำหรับ AI: ปิดไว้เป็นค่าเริ่มต้น เปิดได้ใน Settings → AI & MCP
  - ใช้ token และกำหนดสิทธิ์ได้ (Read หรือ Read & control) และตั้งให้ถามก่อนทุก action ได้
  - tool ออกแบบให้ใช้ token น้อย: อ่านหน้าเป็น Markdown แบบย่อ และดูรายการปุ่มบรรทัดละ 1 รายการ
  - สั่งได้แม้จอ Mac ล็อกอยู่: หน้าเว็บยังทำงานเหมือนเปิดดูอยู่ (หน้าตรวจบอทผ่านได้ ภาพหน้าจอเป็นภาพล่าสุด) พิมพ์แคปชันลงช่องแบบ rich text อย่าง TikTok ได้จริง และคลิกปุ่มที่มีชั้นโปร่งใสบังอยู่ได้

**ติดตั้ง**
1. ดาวน์โหลด [Tern-mac-arm64.dmg](https://github.com/pucksaeroi-beep/tern/releases/latest/download/Tern-mac-arm64.dmg)
2. ลาก Tern ไปไว้ใน Applications
3. เปิดครั้งแรกให้ไปที่ System Settings → Privacy & Security แล้วกด **Open Anyway**

**เว็บภายในบริษัทที่ขึ้นว่า certificate is invalid**
เว็บภายใน (เช่น Git server ของบริษัท) ที่ใช้ใบรับรองของบริษัทเอง หรือแบบ self-signed จะขึ้นหน้า "Can't open this page" ถ้ารู้จักเว็บนั้นให้กดลิงก์ **Visit … anyway** ใต้ปุ่ม Try again เหมือนใน Safari Tern จะจำไว้คู่กับใบรับรองใบนั้น ครั้งต่อไปจึงเข้าได้เลย และแถบที่อยู่จะแสดงไอคอน ⚠︎ แทนรูปกุญแจ ถ้าวันหลังเว็บนั้นใช้ใบรับรองใบอื่น Tern จะถามใหม่ อีกทางหนึ่งคือติดตั้ง CA ของบริษัทลงใน Keychain แล้วเว็บจะเปิดได้ตามปกติ

**ข้อจำกัดที่ควรรู้**
- ติดตั้ง extension ของ Chrome หรือ Edge ไม่ได้ เพราะ engine คือ WebKit
- วิดีโอจากการอัดแท็บไม่มีเสียง (ถ้าต้องการเสียงให้ใช้การอัดทั้งจอพร้อมไมค์)
- การอัดทั้งจอต้องให้สิทธิ์ Screen Recording ครั้งแรก

คู่มือภาษาไทยฉบับเต็มอยู่ในแอป: Help → **Tern Guide**
