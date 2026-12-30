<p align="center">
  <img src="docs/images/groundhog.webp" width="220" alt="A groundhog popping up from behind the FastSign icon">
</p>

<h1 align="center">FastSign</h1>

<p align="center">An iOS signer, done properly.</p>

<p align="center">
  <b><a href="https://app.fastsign.dev">Get the app</a></b> •
  <b><a href="#build-it-yourself">Build it</a></b> •
  <b><a href="https://github.com/fastsign-dev/Burrow">How it's so fast</a></b>
</p>

<br>

Give it an app and your certificate. It signs the app right there on your iPhone, then installs it. You don't need a
computer, and nothing you sign gets uploaded anywhere.

## Why?

The other signers never felt like they were made for the average person. Installing an app took way more than a few
clicks, there was always another step. I just wanted something that works, no matter who's using it.

So here you find an app, tap Get, and that's pretty much it.

I've been working on FastSign since early November. The app itself started in mid-December, in a private repo.

## It's also stupidly fast

<p align="center">
  <img src="docs/images/speed.webp" width="830" alt="FastSign signed itself in 0.05 seconds. Pokémon GO took 0.3s, MyFitnessPal 0.4s, Duolingo with its 6,142 files 0.5s, and a huge 1.27 GB game 1.1s.">
</p>

That's on my iPhone. You still have to wait for iOS to install it after that. Can't fix that one, sorry.

### How?

Most signers unzip the app, sign it, zip it all back up and give it to iOS, which then unzips it again. For a big game
that's a lot of waiting around for zips.

So I wrote **[Burrow](https://github.com/fastsign-dev/Burrow)**. It never unzips anything. It signs the app while it's
still packed, and starts handing it to iOS before it's even done. If an app is too weird for it, [zsign](https://github.com/zhlynn/zsign) takes over and does it the
normal way.

It's on by default. If it ever gets in your way, turn it off in **Settings > Faster signing**. If you like this kind of
thing, [here's how it works](https://github.com/fastsign-dev/Burrow/blob/main/docs/how-it-works.md).

## What else?

- Add any AltStore or Feather source. Someone had a 300 MB one and it broke everything, so now those work too.
- Rename apps, change the bundle ID, install the same app twice, or pick a different certificate for each one.
- Tweaked apps often crash the second you open them. It fixes the usual reasons while it signs.
- When something fails, it tells you why in actual words, and what to do about it.
- There's a groundhog in there somewhere. Good luck.

## Get it

[app.fastsign.dev](https://app.fastsign.dev). It's free. You need iOS 17 or newer and your own certificate.

## Build it yourself

You need Swift 6.4 or Xcode 27, and [xtool](https://xtool.sh). It builds on Linux too. I don't even use a Mac for it.

```bash
bin/build --release      # makes build/FastSign.ipa
```

Sign that with whatever you've got. After that, FastSign can sign itself.

Two things are different in your own build:

- **There's no store.** That part isn't in here, so you start on an empty Sources page and add your own.
- **It won't update itself**, because it would just replace your build with mine.

## Break it, fix it

If an app won't sign or won't open, press **Copy Log** and [open an issue](https://github.com/fastsign-dev/FastSign/issues).
It leaves out your name, your team and any links. Please don't attach the actual app.

If you want to change something, [docs/HACKING.md](docs/HACKING.md) shows you where everything lives. `bin/test` runs all
the tests on Linux, no iPhone needed. For anything big, ask me first so you don't waste your time.

## Thanks to

- [zsign](https://github.com/zhlynn/zsign), which does the signing whenever Burrow won't
- [ElleKit](https://github.com/tealbathingsuit/ellekit), which keeps tweaks running
- [OpenSSL](https://github.com/openssl/openssl), for the crypto I'm not brave enough to write
- [xtool](https://xtool.sh), for iOS apps without a Mac
- IBM Plex Mono, for the nice numbers

## Licence

[AGPL-3.0](LICENSE). Do what you like with it, but if you share your version, or run it for other people, share your
code too.

The name, the icon and the groundhog are mine, see [NOTICE](NOTICE). Get your own groundhog.

And only sign apps you're allowed to, with a certificate that's actually yours.
