# iPod Extract Tool

A Python command-line tool that reads the iTunesDB database on a classic iPod, extracts track metadata, and can copy selected audio files to a folder.

## Requirements

- Python 3.8 or later
- A classic iPod mounted in disk mode
- Read access to `iPod_Control/iTunes/iTunesDB`

The tool uses only the Python standard library.

## Usage

List playlists or genres:

```bash
python ipod_extract.py D: --list-playlists
python ipod_extract.py D: --list-genres
```

Preview an export without copying audio files:

```bash
python ipod_extract.py D: --dry-run
```

Export tracks to a folder:

```bash
python ipod_extract.py D: --output ./export
```

Filter by genre, keyword, or playlist:

```bash
python ipod_extract.py D: --output ./export --filter classical
python ipod_extract.py D: --output ./export --keywords "jazz,miles davis,coltrane"
python ipod_extract.py D: --output ./export --playlist "Classical"
```

Use `--csv-only` to create metadata and search queries without copying audio files. The default output directory is `./iPod_Export`.

## Output

- `tracks_for_spotify.csv`: track metadata and Spotify search queries
- Copied audio files named `Artist - Title`
- `not_found.txt`: source files the tool could not read

## Limitations

- Designed for iPod classic and iPod nano devices that use the iTunesDB format. It has not been validated against iPod touch or iPhone databases.
- The built-in classical filter is a starter keyword list. Adjust it for your library as needed.
- The script reads the iPod database and copies audio to the output location. It does not modify the iPod database.
- Inspect the generated CSV and copied files before importing or sharing them. They can contain personal music metadata.

## License

See the repository's MIT License.


