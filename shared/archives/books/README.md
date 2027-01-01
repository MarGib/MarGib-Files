# Books for the tests of all systems

`make.py` made them, with words of our own. `books.json` says what has to come out of each, in short words that `check.py` explains:
`item1 4: four` is an item of the first level with the number 4, `<b|word>` is bold, `<3|1>` is a link.

- `everything.epub`: every kind of block and run, contents in EPUB 3, a cover
- `old.epub`: EPUB 2 in an old code page, tags without an end, names with other capital letters
- `plain.mobi`: a Kindle book without contents, so its headings take their place
- `fixed.epub`: pages with a fixed look, a picture in the place of a page, from right to left
- `locked.epub`, `locked.mobi`, `locked.kfx`: locked, `new.kfx`: not supported; `locked-fonts-only.epub` opens
- `harmful.epub`: paths that lead out of the book, thousands of elements inside of each other
