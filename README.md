# asterisk-image

A small Docker image with plain [Asterisk](https://www.asterisk.org/) built
from source, for a small SIP-only PBX: `chan_pjsip`, RTP, the dialplan, the
codecs G.722, A-law, µ-law and GSM, the English and Russian core sounds, and
music on hold. Sounds and music are in G.722 and A-law. The exact set
of modules is in [modules.txt](modules.txt); nothing else is compiled. SRTP,
voicemail and presence (BLF) are not included.

The image contains no configuration. Mount yours at `/etc/asterisk`.

## Run

[examples/etc-asterisk](examples/etc-asterisk) is a minimal configuration with
two placeholder endpoints, `alice` and `bob`, and an `echo` extension. Copy it
and change the passwords before exposing it to any network.

```sh
docker run -d --name asterisk --network host \
  -v "$PWD/examples/etc-asterisk:/etc/asterisk:ro" \
  -v asterisk-state:/var/lib/asterisk \
  ghcr.io/grechka-family/asterisk:22.12.0

docker exec asterisk asterisk -rx 'pjsip show endpoints'
docker logs -f asterisk
docker stop asterisk
```

The essential part of `pjsip.conf` for one phone:

```ini
[transport-udp]
type = transport
protocol = udp
bind = 0.0.0.0:5060

[alice]
type = endpoint
context = home
disallow = all
allow = g722,alaw,ulaw
auth = alice
aors = alice

[alice]
type = auth
auth_type = digest
username = alice
password = change-me-alice

[alice]
type = aor
max_contacts = 1
qualify_frequency = 60
```

Things to know:

- Asterisk runs in the foreground as UID and GID 5060, so the mounted files
  must be readable by that user. It needs no capabilities.
- `/etc/asterisk` can be read-only. So can the root file system, if
  `/var/run/asterisk` and `/var/lib/asterisk` are writable by UID 5060.
- `/var/lib/asterisk` holds the internal database, including the current
  registrations. Keep it on a volume if they should survive a restart. Sounds,
  music and documentation are in `/usr/share/asterisk`; do not set `astdatadir` to
  another path.
- Asterisk logs an error at start for some optional files that do not exist,
  such as `acl.conf`. The example has empty ones to keep the log clean.
- `logger.conf` should send messages to `console`, which is the standard
  output of the container.
- `SIGTERM` hangs up active calls and stops Asterisk.
- RTP needs the UDP port range from `rtp.conf` to be reachable, hence
  `--network host` above.
- For Russian prompts set `language = ru` on the endpoint.

## Music on hold

A caller on hold hears the `default` class of
[musiconhold.conf](examples/etc-asterisk/musiconhold.conf), which plays the
files in `/usr/share/asterisk/moh`. To use your own music, mount a directory
over it; the configuration stays the same:

```sh
  -v "$PWD/my-music:/usr/share/asterisk/moh:ro"
```

The files must be readable by UID 5060. Usable formats are `.g722`, `.alaw`,
`.ulaw`, `.gsm`, `.sln16`, and `.wav` with 16-bit mono PCM at 8 kHz; MP3 is not
supported. To convert a file:

```sh
ffmpeg -i song.mp3 -ac 1 -ar 16000 -c:a g722 -f g722 my-music/song.g722
ffmpeg -i song.mp3 -ac 1 -ar 8000 -c:a pcm_alaw -f alaw my-music/song.alaw
```

If the same piece exists in several formats under one base name, Asterisk
picks the one that needs the least conversion for the call.

The included music is the Asterisk "opsound" set by Macroform, Manolo Camp and
Reno Project, distributed under the
[Creative Commons Attribution-ShareAlike 3.0](https://creativecommons.org/licenses/by-sa/3.0/)
licence. The licence and credits files are next to the music in the image.

## Build and test

```sh
docker build -t asterisk-image:dev .
tests/smoke.sh asterisk-image:dev
```

The compilation uses two parallel jobs; change that with
`--build-arg BUILD_JOBS=4`. The Dockerfile does not depend on the CPU
architecture, and `BUILD_NATIVE` is off, so the result is not tied to the CPU
of the build machine.

To add a module, add its name to `modules.txt`. The build fails if a listed
module cannot be built or an unlisted one appears.

## Bump the version

1. Set `ASTERISK_VERSION` and `ASTERISK_SHA256` in the `Dockerfile`. Take the
   hash from `asterisk-<version>.sha256` on
   [downloads.asterisk.org](https://downloads.asterisk.org/pub/telephony/asterisk/releases/)
   and check the tarball against its `.asc` signature. Releases are signed with
   the key `F2FC 93DB 7587 BD1F B49E  045A 5D98 4BE3 3719 1CE7`.
2. If the build stops at a `grep` for `PJPROJECT_VERSION`,
   `CORE_SOUNDS_VERSION` or `MOH_VERSION`, the release uses a newer pjproject,
   sound set or music set.
   Update those versions and hashes too.
3. Build, run the smoke test, open a pull request and merge it.
4. Tag the merge commit and push the tag. Drone builds only on tags.

Tags follow the Asterisk version, without a `v`:

- `22.12.0` for the first build of a version. It publishes the image tags
  `22.12.0`, `22.12` and `22`.
- `22.12.0-1`, `22.12.0-2` and so on for rebuilds of the same version, for
  example to pick up a new Debian base image (`DEBIAN_TAG`). A rebuild
  publishes only its own tag; `22.12` and `22` stay on the first build.

## CI signature

The pipeline is protected in Drone, so `.drone.yml` must be signed again after
every change: `drone sign grechka-family/asterisk-image .drone.yml --save`.
