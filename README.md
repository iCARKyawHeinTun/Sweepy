# Sweepy

A mail app for macOS that keeps your inbox free of senders you never want to hear from.

## Sound familiar?

You open your laptop. Coffee in hand, you are ready to work or study. But first, a quick look
at your email: there are new messages.

Anything important? No.

A shop you bought one thing from three years ago. A newsletter you signed up for without
noticing. A company whose name you don't even recognise, yet somehow it knows yours.

You click **Unsubscribe**. You have clicked it before. A week later they are back, sometimes
from a different list of the same company, sometimes from a slightly different address, as if
nothing happened. And with real spam, clicking Unsubscribe only tells the sender that your
address works. Blocking tells them nothing.

So you do the responsible thing and keep your inbox tidy. You delete them today. You delete
them tomorrow. You delete them again the day after, and every single day after that.

**Sweepy is here to end that.**

You block a sender once. From that moment on, their emails disappear from your inbox as they
arrive, on their own, every day, without you lifting a finger. The next time you open your
inbox, the senders you blocked are simply not there.

## How it works

Block a sender once. From then on, their emails leave your inbox as they arrive, wait a few
days in a Gmail label called **Deleting soon** (in case you change your mind), and then move
to Gmail's Trash. Everything runs on fixed rules on your Mac: no AI, no server, no analytics.
Your mail only travels between your Mac and Google.

Sweepy is also a complete mail app: Inbox, Starred, Sent, Drafts, Spam, Trash and your Gmail
labels, with reading, replying, archiving, starring and search.

![Blocking a sender: only this address, or the whole domain](docs/screenshots/block-window.png)

| Deleting soon | Block list | Log |
| --- | --- | --- |
| ![Blocked mail waiting before it moves to Trash, grouped by sender](docs/screenshots/deleting-soon.png) | ![The block list, with Gmail filters in step](docs/screenshots/block-list.png) | ![The log of every filtered email](docs/screenshots/log.png) |

<sub>Screenshots from a real inbox. Personal details are blurred, and the Block window shows an example sender.</sub>

- [What Sweepy does](#what-sweepy-does)
- [Before you start](#before-you-start)
- [Install](#install) (about 30 minutes, once)
- [Using Sweepy](#using-sweepy)
- [Problems and answers](#problems-and-answers)
- [Updating and removing Sweepy](#updating-and-removing-sweepy)
- [For developers](#for-developers)
- [License](#license)

---

## What Sweepy does

**Blocking**

- Click **Block** (the hand icon, or ⇧⌘B) on any email. Sweepy asks:
  - block only this address, or the whole domain (for example everything from `shop.com`)?
  - leave the sender's emails that are already in your inbox, or move them too? It shows how many.
- It warns you if you have replied to this sender before, because they may be a real contact.
- A message "Blocked …" appears with **Undo**, which also brings back any emails it moved.
- You can also paste a whole list of addresses and domains at once in **Block list** > **+ Add**.

**What happens to blocked mail**

1. A new email from a blocked sender leaves the inbox and gets the label **Deleting soon**.
2. It waits there 7 days. You can choose 3, 7, 14 or 30 days in Settings.
3. Sweepy checks the email once more, then moves it to Gmail's Trash. Gmail empties Trash after 30 days.

Changed your mind? Click **Rescue** in **Deleting soon**. Or, on your phone or in the
Gmail website, move the email back to the inbox, star it, or remove the label. Sweepy notices,
and it never filters that email again.

**Rules Sweepy always follows**

- It checks the real sender address, not the display name, and ignores upper and lower case.
- A domain block for `shop.com` also covers `mail.shop.com`, but never `myshop.com`.
- It acts on single emails, not whole conversations, so other people's replies stay where they are.
- It never touches starred emails.
- It never deletes anything permanently; it only moves emails to Gmail's Trash.
- A new block applies to emails that arrive from then on. Older emails in your inbox move
  only if you choose so when blocking.
- **Dry run** is on when you first start Sweepy: it shows what it *would* filter and changes
  nothing in Gmail, until you turn dry run off in Settings.

**Gmail filters: blocked mail is handled even when Sweepy is closed**

For each blocked sender, Sweepy keeps a filter in your Gmail account. Gmail applies it the
moment an email arrives, so blocked mail never shows up in your inbox, on any device. In
Settings you choose what the filters do:

- **Wait in Deleting soon, then Trash** (default): the move to Trash after the waiting time
  happens while Sweepy is open.
- **Go straight to Trash**: Gmail moves blocked mail to Trash on arrival, even if Sweepy stays
  closed for months. There is no waiting time and no Rescue; restore an email from Trash instead.

Gmail's filters match a little loosely (a filter for `shop.com` may also catch `myshop.com`).
Whenever Sweepy is open, it puts such emails back in your inbox.

**Log**

Every email Sweepy filters is listed in **Log**: date received, date filtered, sender, subject,
a short preview, the rule that filtered it, and its status (Waiting, Rescued or Deleted). The
log stays after the emails are gone. You can search it and export it as a CSV file.

When you open Sweepy, a bar above the inbox sums up what was filtered since you last looked
("14 emails filtered since Monday, from Shop A, News B and 3 more"). **Review** shows just those
emails, so anything blocked by mistake is easy to rescue.

**More**

- Several Gmail accounts, each with its own inbox, block list, Deleting soon, log and settings.
- External images in emails are blocked until you allow them (once, per sender, or always),
  so senders cannot track when you open their email.
- Runs in the menu bar: closing the window keeps Sweepy working. Optional start at login.
- Light and dark mode, and keyboard shortcuts for almost everything.

---

## Before you start

Sweepy is not in the App Store, and there is no ready-made download. You build it yourself
on your Mac, with free tools, by following the steps below. No programming is needed: you
copy a few commands and click through some Google pages.

**Why?** Google only lets an app read Gmail if the app is registered with Google. Big mail apps
register once for all their users, which needs a paid security review. Sweepy has no company
and no server behind it, so each person registers their own private copy, for free, in their
own Google account. That also means nobody else, including the people who wrote Sweepy, ever
has access to your mail.

**You need**

- A Mac with **macOS 14 (Sonoma)** or newer.
- About 15 GB of free disk space for Xcode.
- A **Gmail account** (or a Google Workspace account with Gmail).

---

## Install

### Step 1: Install the tools (once)

1. **Xcode**: open the App Store, search for **Xcode**, click **Get**. It is large and takes a
   while to download. Open it once afterwards and accept the license; if it offers to install
   extra components, click **Install**.
2. **Homebrew**: open **Terminal** (⌘ Space, type "Terminal"). Go to <https://brew.sh>, copy the
   install command shown there, paste it into Terminal and press Return. Follow what it prints
   at the end (it may ask you to run two more lines).
3. **XcodeGen**: in Terminal, run:

   ```bash
   brew install xcodegen
   ```

### Step 2: Download Sweepy

On this GitHub page, click the green **Code** button > **Download ZIP**. Open the ZIP file in
your Downloads folder, and move the `Sweepy` folder to a place you will keep, for example your
home folder. (If you use git: `git clone` the repository instead.)

### Step 3: Register Sweepy with Google (once)

You create a free Google Cloud project that allows your copy of Sweepy to access your Gmail.
Google changes these pages now and then; if a button has a slightly different name, look for
the closest match.

**3.1 Create a project**

1. Open <https://console.cloud.google.com> and sign in with your Gmail account.
2. If asked, accept the terms of service.
3. At the top left, click the **project picker** (it may say "Select a project").
4. Click **New project**. Name: `Sweepy`. Click **Create**.
5. Wait for the notification, then check that the project picker shows **Sweepy**.
   If it doesn't, open the picker, click the **All** tab, and choose Sweepy.

**3.2 Turn on the Gmail API**

1. Open <https://console.cloud.google.com/apis/library/gmail.googleapis.com>.
2. Check that the project picker says **Sweepy**, then click **Enable**.

**3.3 Set up the sign-in screen**

1. Open <https://console.cloud.google.com/auth/branding>. If you see
   "Google Auth Platform not configured yet", click **Get started**.
2. **App information**: App name `Sweepy`, User support email: your address. Click **Next**.
3. **Audience**: choose **External** (or **Personal**, if it is offered). Click **Next**.
4. **Contact information**: your email address. Click **Next**.
5. Tick "I agree to the Google API Services: User Data Policy", click **Continue**, then **Create**.
6. Open **Data Access** (<https://console.cloud.google.com/auth/scopes>) > **Add or remove scopes**.
   In the filter box, find and tick these two, then click **Update** and **Save**:
   - `https://www.googleapis.com/auth/gmail.modify`: read, label, send and move emails to Trash.
     It cannot delete emails permanently.
   - `https://www.googleapis.com/auth/gmail.settings.basic`: keep the Gmail filters for blocked senders.

   Neither gives Sweepy your password.

**3.4 Allow your own address**

1. Open **Audience** (<https://console.cloud.google.com/auth/audience>).
2. Under **Test users**, click **Add users**, enter your Gmail address, and click **Save**.
   Add every Gmail address you want to use with Sweepy.

While the app is in this **Testing** state, Google asks you to sign in again in Sweepy about
every 7 days. To avoid that, click **Publish app** on the same page. Google may first ask for
a home page and a privacy policy link on the Branding page; a link to this repository works as
the home page, and to its [Privacy](#privacy) section as the privacy policy. You do not need
to submit the app for verification: it is only used by you.

**3.5 Create the client and put it into Sweepy**

1. Open **Clients** (<https://console.cloud.google.com/auth/clients>) > **Create client**.
2. Application type: **Desktop app**. Name: `Sweepy`. Click **Create**.
3. A window shows a **Client ID** (ending in `.apps.googleusercontent.com`) and a
   **Client secret** (starting with `GOCSPX-`). Click **Download JSON** to keep a copy; Google
   may show the secret only once.
4. In Terminal, go into the Sweepy folder and create your settings file. If the folder is
   somewhere else, change the first line:

   ```bash
   cd ~/Sweepy
   cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
   open -e Config/Secrets.xcconfig
   ```

5. TextEdit opens. Replace the two example values with yours, then save (⌘S) and close:

   ```
   GOOGLE_CLIENT_ID = 1234567890-abc...apps.googleusercontent.com
   GOOGLE_CLIENT_SECRET = GOCSPX-...
   ```

Keep this file private. If you put your copy of Sweepy on GitHub, the file is left out
automatically (it is listed in `.gitignore`).

### Step 4: Build and install

In Terminal, in the Sweepy folder:

```bash
./install.sh
```

This checks Sweepy's rules with its tests, builds the app, and copies it to your
Applications folder. It takes a few minutes the first time. Then open Sweepy from Spotlight
(⌘ Space, type "Sweepy").

### Step 5: First start

1. Click **Sign in with Google**. Your browser opens Google's sign-in page. Choose your account.
2. Google warns **"Google hasn't verified this app"**. This is expected: the app is your own
   copy, registered by you. Click **Continue** (or **Advanced** > **Go to Sweepy (unsafe)**),
   tick the Gmail permissions, and click **Continue**.
3. The browser says "Sign-in finished". Go back to Sweepy.
4. **Dry run is on.** Block a sender or two, and watch **Deleting soon** and **Log**: entries
   are marked as previews, and Gmail is not changed.
5. When it looks right, open **Settings** (⌘,) and turn off **Dry run**.
6. Optional: in Settings, turn on **Start Sweepy at login**.

macOS may ask **"Sweepy wants to use your confidential information stored in … in your
keychain"**. That is where Sweepy keeps your Google sign-in. Enter your Mac password and
click **Always Allow**. See [Problems and answers](#problems-and-answers) if this repeats.

---

## Using Sweepy

### The sidebar

- **Mail**: Inbox, Starred, Sent, Drafts, Spam, Trash. Under **Labels** (click to open), your
  Gmail labels.
- **Sweepy**: **Deleting soon** (each email shows the days left, with **Rescue**), **Block list**
  (search, add, unblock) and **Log**.
- At the top: the account menu, to switch accounts or **Add Gmail account…**.

When you unblock a sender, Sweepy asks what to do with their emails still waiting: put them
back in the inbox, or let them finish waiting.

### The menu bar icon

The envelope-with-broom icon in the menu bar shows the status of each account, and has
**Check now**, **Pause auto-cleaning**, **Open Sweepy** and **Quit Sweepy**. Closing the window
keeps Sweepy running; use **Quit** to stop it.

While Sweepy is open, it checks for new mail every minute, and also when it starts and when
your Mac wakes up or comes back online. If your Mac was off, it catches up by itself.

### Settings (⌘,)

Settings belong to the account shown in the window.

- **Cleaning**: waiting time (3, 7, 14 or 30 days), dry run, pause.
- **Gmail filters**: their status, and what they do with blocked mail.
- **Privacy**: external images (ask each time, or always load), and the senders you allowed.
- **App**: appearance (automatic, light, dark), start at login.
- **Account**: sign out, remove the account from Sweepy, add another account.

### Several Gmail accounts

Click your address at the top of the sidebar > **Add Gmail account…**, and pick the other
account in the browser. Each account has its own inbox, block list, Deleting soon, log and
settings (dry run starts on for each new account). All accounts are cleaned in the background.
Remember to add each address as a test user first (Step 3.4).

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘1 to ⌘6 | Inbox, Starred, Sent, Drafts, Spam, Trash |
| ⌘7 to ⌘9 | Deleting soon, Block list, Log |
| ⌃⌘1, ⌃⌘2, … | Switch Gmail account |
| ⌘N | New email |
| ⌘Return | Send (in the compose window) |
| ⌘S | Save as draft (in the compose window) |
| ⌘R | Reply |
| ⌘E | Archive |
| ⌘⌫ | Move to Trash (the next email opens) |
| ⇧⌘J | Report spam, or Not spam (in Spam) |
| ⇧⌘L | Star, or remove the star |
| ⇧⌘B | Block the sender |
| ⇧⌘A | Add to the block list (on the Block list screen) |
| ⇧⌘E | Export the log as CSV (on the Log screen) |
| ⇧⌘N | Check now |
| ⇧⌘R | Refresh the list |
| ⌘Z | Undo (while a message with Undo is showing) |
| ⌘F | Search |
| ⌘, | Settings |

### Privacy

- Sweepy connects only to Google (`accounts.google.com`, `oauth2.googleapis.com`,
  `gmail.googleapis.com`). During sign-in it briefly listens on `127.0.0.1` on your Mac to
  receive Google's answer. There is no Sweepy server, no analytics and no tracking.
- Your Google sign-in is stored in the macOS Keychain. Sweepy never sees your password.
- The block list, log and settings are stored only on your Mac, in
  `~/Library/Containers/local.sweepy.Sweepy/`.
- Emails are not saved to disk. Scripts in emails never run, external images load only when
  you allow them, and links open in your normal browser.

---

## Problems and answers

| You see | What to do |
| --- | --- |
| "missing its Google sign-in setup" | `Config/Secrets.xcconfig` is missing or still has the example values. Fix it (Step 3.5), then run `./install.sh` again. |
| `./install.sh`: "xcodegen: command not found" | Install it: `brew install xcodegen` (Step 1). |
| `./install.sh`: "xcodebuild requires Xcode" | Install Xcode from the App Store and open it once. Then run `sudo xcode-select -s /Applications/Xcode.app` and try again. |
| Browser: `Error 403: access_denied` | Your address is not a test user (Step 3.4), or you picked another Google account. |
| Browser: `redirect_uri_mismatch` | The client is not a **Desktop app**. Create a new client of type Desktop app (Step 3.5). |
| "Your Google sign-in expired" | Click **Sign in again**. If this happens every 7 days, your Google app is in Testing state (Step 3.4). Changing your Google password also signs Sweepy out. |
| The Keychain question appears after every update | Each build counts as a new app for macOS. Click **Always Allow**. To stop it, sign builds with a free Apple account: in Xcode > Settings > Accounts add your Apple ID, then in `Config/Secrets.xcconfig` remove the `//` before `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY` and enter your Team ID. |
| "No internet connection" or "Gmail is busy" | Nothing to do. Sweepy waits and tries again; nothing is lost or done twice. |
| An email was filtered by mistake | **Deleting soon** > **Rescue**. Or, in Gmail on any device, move it back to the inbox, star it, or remove the "Deleting soon" label. |
| Gmail filters say "need one more permission" | Click **Sign in again** and allow both permissions. |
| The "Deleting soon" label was deleted in Gmail | Sweepy creates it again. Emails that lost the label count as rescued. |

---

## Updating and removing Sweepy

**Update**: download the new version (Step 2), copy your `Config/Secrets.xcconfig` from the old
folder into the new one, and run `./install.sh` in the new folder. Your block list, log and
settings are kept.

**Remove**:

1. Quit Sweepy from its menu bar icon, and delete Sweepy from the Applications folder.
2. Remove its access to your Google account at <https://myaccount.google.com/permissions>.
3. In Gmail settings > **Filters and Blocked Addresses**, delete the filters that add the
   label "Deleting soon" (or remove each account in Sweepy's Settings first, which does this for you).
4. Optional: delete `~/Library/Containers/local.sweepy.Sweepy` (Sweepy's data on your Mac),
   and the Google Cloud project.

---

## For developers

Sweepy is written in Swift and SwiftUI. The Xcode project is generated from `project.yml`
with XcodeGen and is not part of the repository.

```
Sweepy/              the app
  App/               app start, accounts, settings, menu bar
  Auth/              Google sign-in (browser + PKCE, loopback redirect, Keychain)
  Gmail/             Gmail REST API client, MIME reading and writing
  Data/              local SwiftData database
  Views/             SwiftUI screens
SweepyCore/          the rules, as a Swift package with tests (no network, no UI)
Config/              build settings; Secrets.xcconfig (yours, git-ignored)
Design/AppIcon.svg   the app icon
install.sh           test, build, install
```

The rules (sender matching, the waiting timer, rescue detection, catching each email only
once, catching up after the Mac was off, Gmail filter planning) are in `SweepyCore` and run
against a fake Gmail in the tests:

```bash
cd SweepyCore
swift test
```

To work in Xcode: `xcodegen generate`, then `open Sweepy.xcodeproj` and press ⌘R. Run
`xcodegen generate` again after adding files.

---

## License

Sweepy is licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE.md).

In short (the license text is what counts):

- **Allowed**: using Sweepy for yourself, changing it, and sharing it, also changed copies,
  for noncommercial purposes. Charities, schools, public research and government
  institutions may use it too.
- **Not allowed**: any commercial use, such as selling Sweepy or a changed copy, including it
  in a paid product or service, or using it for a business.
- Anyone who shares Sweepy must include the license and this line:

Required Notice: Copyright (c) 2026 Sweepy

For commercial use, ask the copyright holder for a separate license.
