# Archives for the tests of all systems

`cases.json` says what has to come out of every archive here. `make.py` made both; run it only to add a case.

- `content`: files that most of the archives hold, with their size, CRC-32 and time.
- `cases`: `files` are all parts, and any of them opens the whole. `entries` is a list, or `"content"`. Further fields:
  - `password`; with `names_need_password` not even the list opens without it
  - `error`: the file does not open at all
  - `fails`: these files cannot be read, all others can
  - `unsafe`: how many entries lead out of the folder and must not even be listed
  - `skipped`: how many others are left out when everything is unpacked, `links`: the links that are made
  - `language`: names in an old code page; the right one is found for this language
  - `same_names`: two entries want one name, and both have to be there at the end
  - a size of `null` means that the archive does not tell it
- `damage`: change one byte or cut the end in many places. Every file that comes out must still have its right sum, there must be
  no silent error, and no archive may take longer than a few seconds. Damage in names or dates may stay unnoticed.

On Windows links and forbidden names (`names-devices.zip`) have rules of their own, and macOS writes names as composed letters.
