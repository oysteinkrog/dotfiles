---
name: update-profile-picture
description: Change Oystein's profile picture everywhere at once (home and office desktop login and lock screens, GitHub, X, LinkedIn, Gravatar, Discord, work Slack, Google account), check each place, and keep the old pictures so they can be put back. Use when Oystein says "set this as my profile picture", "update my profile picture everywhere", "change my avatar", names a picture for GitHub, X or Twitter, LinkedIn, Gravatar, Discord, Slack, Google or the login screen, or wants the old picture back.
---

# Update the profile picture everywhere

Every step here was done on 2026-12-27 (X, LinkedIn, Gravatar and Discord on 2026-12-29), except where it says otherwise.

| Place | How | Who |
|---|---|---|
| Home and office desktop | `~/.face` and AccountsService | agent |
| GitHub | Chrome, `github.com/settings/profile` | agent |
| X (`@oysteinkrog`) | Chrome, `x.com/settings/profile` | agent |
| LinkedIn | Chrome, `linkedin.com/in/me/` | agent |
| Gravatar (private address) | personal Chrome, `gravatar.com/profile/avatars` | agent, after Oystein signs in |
| Discord (`oysteinkrog`) | personal Chrome, User Settings, Edit Profiles | agent, after Oystein signs in |
| Work Slack | the Slack desktop app, or Chrome if it is signed in | agent, after Oystein signs in |
| Google | Chrome, `myaccount.google.com/personal-info` | easiest for Oystein |

Not done yet: any other site. If Oystein says "everywhere", do these eight and ask in one
question whether there are more. Oystein said no on 2026-12-29 to Zendesk, the company website and the
work address on Gravatar. When you add one, add it to the table.

## Before you change anything

1. **Oystein names the picture and the places.** That is the yes for those places only. A
   liked or starred picture is not a yes. For a place that was not named, ask.
2. **Ask which Google account**, private or work, if it was not said. Look at the picture that is
   there now. If it shows other people, say so before you replace it.
3. **Save the old pictures** in `~/Pictures/profile-pictures/final/before/`, with the date in
   the name. Never overwrite a file there.
   - Desktop: copy `~/.face` from each machine.
   - GitHub: `https://avatars.githubusercontent.com/<login>?s=460`
   - X: the `pbs.twimg.com/profile_images/...` image on the page, without the size (`_200x200`) in the name
   - LinkedIn: the "Profile image" in the photo window, with the whole address (it needs the part after `?`)
   - Slack: `profile.image_original` from `users.info`
   - Google: the `lh3.googleusercontent.com/a/...` image on the page, with the size at the end
     changed to `=s0`
4. **Make the files** in `~/Pictures/profile-pictures/final/`, square, from the PNG original:

   ```sh
   magick ORIGINAL.png -resize 1024x1024 -strip -quality 94 NAME-1024.jpg   # web, keep under 1 MB
   magick ORIGINAL.png -resize 1024x1024 -unsharp 0x2.5+1.3+0 -strip -quality 95 NAME-desktop-sharp.jpg   # desktops
   ```

   The desktops get a sharpened file because their screens run at 125% (home) and 110% (office).
   At such a scale the lock and login screens resize the picture twice, and it looks blurry. Keep
   that file under 1 MB, or AccountsService may refuse it (limit from memory, not tested).

   Look at the picture as a small circle first. GitHub and Slack show it at 20 to 40 px.

## Home and office desktops

Run this on each machine. For the other one, copy the file with `scp` to `~/.face` and run the
rest over `ssh`. The remote shell is fish, so do not use `$?`.

```sh
cp NAME-desktop-sharp.jpg ~/.face
ln -s .face ~/.face.icon      # only if the link is missing
sudo -n busctl --system call org.freedesktop.Accounts /org/freedesktop/Accounts/User1000 \
  org.freedesktop.Accounts.User SetIconFile s /home/oystein/.face
```

AccountsService copies the file to `/var/lib/AccountsService/icons/oystein`. The login screen
cannot read the home folder, so `~/.face` alone is not enough.

Check: `md5sum ~/.face /var/lib/AccountsService/icons/oystein` gives the same sum twice.

Both desktops sign in automatically, so the **lock screen** is the one Oystein sees.

**Size of the picture.** Our own builds of the lock and login screens (recipes `plasma-desktop` and
`plasma-login-manager` in `~/src/localbuilds`) have a setting for it. The normal size is 7. Both
desktops use 28 since 2026-12-28. No new build is needed to change it:

- Lock screen: `kwriteconfig6 --file kscreenlockerrc --group Greeter --group LnF --group General --key faceSize 28`
- Login screen: `FaceSize=28` under `[Greeter]` in `/etc/plasmalogin.conf` (root)

**Both desktops show a living picture (a shader), not `~/.face`.** A new `~/.face` does not show there until
the living picture is switched off or changed. The settings are in the same two places:

- `faceShader` and `FaceShader`: the name of a folder in `/usr/share/live-face/`, now `e02` (dark) or `m18`
  (light, white background). Empty shows the still picture.
- `alwaysShowFace` and `AlwaysShowFace`: `true` keeps the picture on the screen when nobody touches the computer.

How to make and install an effect: `login-shader/README.md` in `~/Pictures/profile-pictures`.

**The name under the picture** is the full name of the account. Change it with the same `busctl`
call, with `SetRealName s "Øystein Krog"` in place of `SetIconFile s ...`.

## GitHub

There is no API for this. Load `claude-in-chrome`.

1. Open `https://github.com/settings/profile` and check that the login is right.
2. Use `find` to get the hidden file input "Upload a photo...", and `file_upload` with the
   1024 px JPEG. Do not click the Edit button: it opens a file window that you cannot see.
3. Look at the crop, then press "Set new profile picture".

Check: download the public avatar again and compare it with the new file. Some pages show the old
picture for a few minutes.

## X

Load `claude-in-chrome`.

1. Open `https://x.com/settings/profile`. It opens the "Edit profile" window. Check that the account at
   the bottom left is `@oysteinkrog`.
2. The page has three hidden file inputs: banner photo, avatar photo, and the one for a new post. Use
   `find` to get the one for the **avatar photo**, and `file_upload` with the 1024 px JPEG. Do not click
   the picture: it opens a file window that you cannot see.
3. Look at the crop, press "Apply", check that only the picture changed, and press "Save".

Do not use "Edit Photo" (Imagine): that is X's own AI editor.

Check: open `https://x.com/oysteinkrog`. The picture is new, and its address has a new number.

## LinkedIn

Uses the work picture. Load `claude-in-chrome`.

1. Open `https://www.linkedin.com/in/me/`, click the profile photo, and then "Update".
2. There is no file input until you press "Upload photo", and that opens a file window that you cannot
   see. So run this in the page first. It keeps the input on the page and opens no window:

   ```js
   const c = HTMLInputElement.prototype.click;
   HTMLInputElement.prototype.click = function () {
     if (this.type !== 'file') return c.call(this);
     this.setAttribute('aria-label', 'captured photo file input');
     if (!this.isConnected) document.body.appendChild(this);
   };
   ```

3. Press "Upload photo", get the input with `find`, and use `file_upload`.
4. Look at the crop and press "Save changes".

Check: the profile shows the new photo, and `recent-activity/all/` shows no post about it.

## Gravatar

Many sites show this picture for an email address. The account has only private addresses.

1. Open `https://gravatar.com/profile/avatars` and check that "Choose email" shows the primary address.
2. `file_upload` with the 1024 px JPEG to the file input, look at the crop, and press "Save".
3. That only adds the picture to the list. **Click the new picture, then press "Save Changes".**

Old pictures stay in the list. Check: download the public avatar with `?s=512&t=<time>` and compare it.

## Discord

1. Open `https://discord.com/channels/@me`. If Discord asks to agree to new terms, Oystein does that.
2. User Settings (cog at the bottom left), "Edit Profiles", "Change Avatar".
3. `file_upload` to the file input of "Select an Image", look at the crop, press "Apply", then "Save" in
   the bar at the bottom.

## Work Slack

The bot tokens can read the profile but cannot change the photo. Never take a login token out of
the Slack app or the browser.

Use Chrome if it is signed in to the workspace. If not, use the desktop app. If that is signed out
too, ask Oystein to sign in (Google login), and wait. Do not sign in without a yes.

In the desktop app, tell Oystein first that you will use the mouse and keyboard for a minute:

- `kdotool` needs `KDE_SESSION_VERSION=6` in an agent shell. Find the window with
  `kdotool search --class slack`, bring it to the front, and take a picture of it with
  `spectacle -b -n -a -o FILE`.
- Click with `dotool` (`mouseto X Y`, then `click left`). X and Y are fractions of the whole
  desktop, all screens together. Check the aim with `kdotool getmouselocation` before you click.
- Before every click, check that Slack is the active window. Take a new picture after every click.
- **Never type or paste in the Slack window.** The cursor may be in a channel's message box.
- Path: own picture at the bottom left, Profile, Edit next to the name, Upload Photo.
  "Sign out" is in the same menu, so aim carefully.
- In the "Open File" window, check its title, paste the full path from the clipboard, look, and
  press Enter. Put the old clipboard text back afterwards.
- Press Save in the photo window. That saves the photo at once, so close the profile window with
  Cancel.

Check: `users.info` shows a new `image_original` address, and name and title are unchanged.

## Google

The picker is in a frame that `find` and `file_upload` do not reach, and its file window does not
open while the tab is in the background. So:

1. Open `https://myaccount.google.com/personal-info`, check the account, and open "Profile picture".
2. Ask Oystein to press "Upload from Device" and choose the file. Give the full path.
   Or, with a yes, take over the screen for a minute as for Slack. This second way is not tested.

Google keeps old ones under "Past profile pictures" in the same window.

## Put the old picture back

Use the files in `final/before/` and the same steps.

## When you are done

- Close the browser tabs you opened.
- Tell Oystein place by place: changed and checked, changed by Oystein, or not done and why.
- Update the memory note of the profile picture project with the picture and the date.
