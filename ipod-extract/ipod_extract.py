#!/usr/bin/env python3
"""
ipod_extract.py — Extract music from a classic iPod and prepare for Spotify import.

Parses the binary iTunesDB database directly from a mounted iPod drive,
extracts track metadata (artist, title, album, genre, composer, path),
optionally filters by genre/keywords, copies audio files with clean filenames,
and generates a Spotify-ready CSV with search queries.

Requirements: Python 3.8+ (standard library only — no pip installs needed).

Usage examples:
    # Export everything from iPod on D: to a folder on the Desktop
    python ipod_extract.py D: --output "%USERPROFILE%\\Desktop\\iPod Music"

    # Export only classical tracks
    python ipod_extract.py D: --output "%USERPROFILE%\\Desktop\\Classical" --filter classical

    # Export only tracks matching custom keywords
    python ipod_extract.py D: --output ./export --keywords "jazz,miles davis,coltrane"

    # Dry run — just print what would be exported (no file copies)
    python ipod_extract.py D: --dry-run

    # List all playlists on the iPod
    python ipod_extract.py D: --list-playlists

    # Export a specific playlist by name
    python ipod_extract.py D: --output ./export --playlist "classical"

Author:  Omar Malik (with Antigravity AI assistance)
Date:    2026-10-26
License: MIT
"""

import argparse
import csv
import os
import re
import shutil
import struct
import sys
from collections import Counter
from pathlib import Path

# ═══════════════════════════════════════════════════════════════════════
# iTunesDB binary parser
# ═══════════════════════════════════════════════════════════════════════

# mhod type → field name mapping
MHOD_TYPE_MAP = {
    1: "title",
    2: "path",
    3: "album",
    4: "artist",
    5: "genre",
    6: "filetype",
    7: "eq",
    8: "comment",
    9: "category",
    10: "composer",
    11: "grouping",
    12: "description",
}


def parse_mhod_string(chunk: bytes) -> str:
    """Decode a UTF-16LE or UTF-8 string from an mhod chunk."""
    if len(chunk) < 40:
        return ""
    encoding = struct.unpack("<I", chunk[24:28])[0]
    str_len = struct.unpack("<I", chunk[28:32])[0]
    str_bytes = chunk[40 : 40 + str_len]
    try:
        if encoding == 1:
            return str_bytes.decode("utf-16le", errors="replace")
        elif encoding == 2:
            return str_bytes.decode("utf-8", errors="replace")
        else:
            return str_bytes.decode("latin1", errors="replace")
    except Exception:
        return str_bytes.decode("latin1", errors="replace")


def parse_itunesdb(db_path: str) -> tuple[list[dict], list[dict], dict[int, dict]]:
    """
    Parse an iTunesDB binary file.

    Returns:
        tracks:    list of track dicts (title, artist, album, genre, path, etc.)
        playlists: list of playlist dicts (name, track_count, track_ids)
        track_map: dict mapping track_id → track dict
    """
    with open(db_path, "rb") as f:
        data = f.read()

    if data[:4] != b"mhbd":
        raise ValueError(
            f"Not a valid iTunesDB file (expected 'mhbd' header, got {data[:4]!r})"
        )

    data_len = len(data)
    tracks = []
    track_map = {}

    # ── Pass 1: extract all mhit (track) records ──────────────────────
    offset = 0
    while offset < data_len - 40:
        if data[offset : offset + 4] == b"mhit":
            hdr_len, total_len, num_mhods, track_id = struct.unpack(
                "<IIII", data[offset + 4 : offset + 20]
            )
            if total_len == 0 or offset + total_len > data_len:
                offset += 4
                continue

            track = {"id": track_id}
            mhod_offset = offset + hdr_len
            mhit_end = offset + total_len

            for _ in range(num_mhods):
                if mhod_offset + 16 > mhit_end:
                    break
                m_magic, m_hdr_len, m_tot_len, m_type = struct.unpack(
                    "<4sIII", data[mhod_offset : mhod_offset + 16]
                )
                if (
                    m_magic != b"mhod"
                    or m_tot_len == 0
                    or mhod_offset + m_tot_len > mhit_end
                ):
                    break
                chunk = data[mhod_offset : mhod_offset + m_tot_len]
                if m_type in MHOD_TYPE_MAP:
                    track[MHOD_TYPE_MAP[m_type]] = parse_mhod_string(chunk)
                mhod_offset += m_tot_len

            tracks.append(track)
            track_map[track_id] = track
            offset += total_len
        else:
            offset += 1

    # ── Pass 2: extract all mhyp (playlist) records ───────────────────
    playlists = []
    seen_playlists = set()  # deduplicate (iTunesDB often has two copies)
    offset = 0
    while offset < data_len - 40:
        if data[offset : offset + 4] == b"mhyp":
            hdr_len, total_len, num_mhods, num_tracks = struct.unpack(
                "<IIII", data[offset + 4 : offset + 20]
            )
            mhod_offset = offset + hdr_len
            mhyp_end = offset + total_len
            pl_name = "Unknown"

            for _ in range(num_mhods):
                if mhod_offset + 16 > mhyp_end:
                    break
                m_magic, m_hdr_len, m_tot_len, m_type = struct.unpack(
                    "<4sIII", data[mhod_offset : mhod_offset + 16]
                )
                if (
                    m_magic != b"mhod"
                    or m_tot_len == 0
                    or mhod_offset + m_tot_len > mhyp_end
                ):
                    break
                chunk = data[mhod_offset : mhod_offset + m_tot_len]
                if m_type == 1:
                    pl_name = parse_mhod_string(chunk)
                mhod_offset += m_tot_len

            # Parse mhip entries to get track IDs
            pl_track_ids = []
            cur = mhod_offset
            while cur < mhyp_end - 16:
                if data[cur : cur + 4] == b"mhip":
                    mhip_hdr_len, mhip_tot_len = struct.unpack(
                        "<II", data[cur + 4 : cur + 12]
                    )
                    # Find track_id by checking candidate ints against track_map
                    for i in range(16, min(mhip_tot_len, 60), 4):
                        cid = struct.unpack("<I", data[cur + i : cur + i + 4])[0]
                        if cid in track_map:
                            pl_track_ids.append(cid)
                            break
                    cur += mhip_tot_len if mhip_tot_len > 0 else 4
                else:
                    cur += 1

            dedup_key = (pl_name, num_tracks)
            if dedup_key not in seen_playlists:
                seen_playlists.add(dedup_key)
                playlists.append(
                    {
                        "name": pl_name,
                        "track_count": num_tracks,
                        "track_ids": pl_track_ids,
                    }
                )

            offset += total_len
        else:
            offset += 1

    return tracks, playlists, track_map


# ═══════════════════════════════════════════════════════════════════════
# Genre / keyword filters
# ═══════════════════════════════════════════════════════════════════════

# Built-in classical music filter
CLASSICAL_FILTER = {
    "genres": ["classical"],
    "albums": [
        "pureclassicalchillout",
        "classics 3",
        "classical relaxation",
    ],
    "composers": [
        "beethoven", "mozart", "vivaldi", "chopin", "debussy", "pachelbel",
        "albinoni", "puccini", "tchaikovsky", "tchalkovsky", "holst", "barber",
        "satie", "brahms", "handel", "schubert", "liszt", "wagner",
        "rachmanin", "ravel", "haydn", "mendelssohn", "grieg", "dvorak",
        "mahler", "verdi", "rossini", "strauss", "saint-saens", "sibelius",
        "prokofiev", "khachaturian", "canteloube", "vaughn williams",
        "vaughan williams", "john williams", "borodin", "gershwin",
        "elgar", "faure", "rimsky", "mussorgsky", "shostakovich",
        "bernstein", "copland", "stravinsky", "berlioz", "bizet",
        "delibes", "massenet", "offenbach", "orff",
    ],
    "pieces": [
        "moonlight sonata", "fur elise", "furelise", "canon in d",
        "four seasons", "clair de lune", "adagio", "nocturne",
        "symphony", "concerto", "sonata", "marche slave",
        "fantasia on greensleeves", "swan lake", "sabre dance",
        "eine kleine", "schindler", "air on a g string",
        "carmina burana", "william tell", "ride of the valkyries",
        "ode to joy", "hallelujah chorus", "ave maria", "la traviata",
        "nutcracker", "sleeping beauty", "firebird",
    ],
    "performers": [
        "yo-yo ma", "andre rieu", "rieux", "sarah brightman",
        "bocelli", "pavarotti", "glenn gould", "itzhak perlman",
    ],
    "false_positives": [
        "ginuwine", "punjabi mc", "wu tang clan", "burt bacharach",
        "dusty springfield", "ll cool j", "eric clapton",
    ],
    # Guard words: if "bach" matches, reject if any of these also appear
    "bach_guards": ["bach ke", "bachelor", "bacharach"],
    "ravel_guards": ["gravel"],
}


def matches_classical_filter(track: dict) -> bool:
    """Check if a track matches the built-in classical music filter."""
    f = CLASSICAL_FILTER
    artist = (track.get("artist") or "").strip()
    title = (track.get("title") or "").strip()
    album = (track.get("album") or "").strip()
    genre = (track.get("genre") or "").strip()
    full_lower = f"{artist} {title} {album} {genre}".lower()

    # Reject known false positives
    if any(fp in full_lower for fp in f["false_positives"]):
        return False

    # Genre match
    if any(g in genre.lower() for g in f["genres"]):
        return True

    # Album match
    if any(a in album.lower() for a in f["albums"]):
        return True

    # Composer / name match
    for name in f["composers"]:
        if name in full_lower:
            if name == "ravel" and any(g in full_lower for g in f["ravel_guards"]):
                continue
            return True

    # Special "bach" handling
    if "bach" in full_lower and not any(
        g in full_lower for g in f["bach_guards"]
    ):
        return True

    # Piece keywords
    for piece in f["pieces"]:
        if piece in full_lower:
            return True

    # Performer keywords
    for perf in f["performers"]:
        if perf in full_lower:
            return True

    return False


def matches_keywords(track: dict, keywords: list[str]) -> bool:
    """Check if a track matches any of the user-supplied keywords."""
    full_lower = " ".join(
        (track.get(field) or "").lower()
        for field in ("artist", "title", "album", "genre", "composer", "grouping")
    )
    return any(kw.lower() in full_lower for kw in keywords)


# ═══════════════════════════════════════════════════════════════════════
# File export helpers
# ═══════════════════════════════════════════════════════════════════════


def clean_filename(artist: str, title: str, ext: str) -> str:
    """Build a clean Windows-safe filename from artist and title."""
    raw = f"{artist} - {title}{ext}"
    raw = re.sub(r'[<>:"/\\|?*]', "_", raw)
    raw = re.sub(r"\s+", " ", raw).strip()
    if len(raw) > 200:
        raw = raw[:200].strip() + ext
    return raw


def ipod_path_to_windows(ipod_path: str, drive_letter: str) -> str:
    """Convert iPod colon-separated path to a Windows path."""
    win = ipod_path.replace(":", os.sep)
    if win.startswith(os.sep):
        return drive_letter.rstrip("\\") + win
    return os.path.join(drive_letter, win)


def export_tracks(
    tracks: list[dict],
    ipod_drive: str,
    output_dir: str,
    dry_run: bool = False,
) -> tuple[int, int, list[dict]]:
    """
    Copy audio files and generate CSV.

    Returns (copied_count, error_count, errors_list).
    """
    os.makedirs(output_dir, exist_ok=True)
    csv_path = os.path.join(output_dir, "tracks_for_spotify.csv")
    not_found_path = os.path.join(output_dir, "not_found.txt")

    copied = 0
    errors = []

    with open(csv_path, "w", newline="", encoding="utf-8") as csvf:
        writer = csv.writer(csvf)
        writer.writerow(
            [
                "#",
                "Artist",
                "Title",
                "Album",
                "Genre",
                "Composer",
                "Spotify Search Query",
                "Source File",
                "Exported As",
            ]
        )

        for idx, t in enumerate(tracks, 1):
            artist = (t.get("artist") or "Unknown Artist").strip()
            title = (t.get("title") or "Unknown Title").strip()
            album = (t.get("album") or "").strip()
            genre = (t.get("genre") or "").strip()
            composer = (t.get("composer") or "").strip()
            ipod_path = (t.get("path") or "").strip()

            query = f"track:{title} artist:{artist}"
            src = ipod_path_to_windows(ipod_path, ipod_drive)
            _, ext = os.path.splitext(src)
            if not ext:
                ext = ".mp3"

            dest_name = clean_filename(artist, title, ext)
            dest_path = os.path.join(output_dir, dest_name)

            if dry_run:
                print(f"  [{idx:3d}] Would copy: {dest_name}")
                writer.writerow(
                    [idx, artist, title, album, genre, composer, query, src, "(dry run)"]
                )
            elif os.path.isfile(src):
                try:
                    shutil.copy2(src, dest_path)
                    copied += 1
                    print(f"  [{idx:3d}] Copied: {dest_name}")
                    writer.writerow(
                        [idx, artist, title, album, genre, composer, query, src, dest_path]
                    )
                except Exception as e:
                    errors.append({"idx": idx, "artist": artist, "title": title, "error": str(e)})
                    print(f"  [{idx:3d}] ERROR: {e}")
                    writer.writerow(
                        [idx, artist, title, album, genre, composer, query, src, f"ERROR: {e}"]
                    )
            else:
                errors.append({"idx": idx, "artist": artist, "title": title, "error": "File not found"})
                print(f"  [{idx:3d}] NOT FOUND: {src}")
                writer.writerow(
                    [idx, artist, title, album, genre, composer, query, src, "NOT FOUND"]
                )

    # Write not-found list
    if errors:
        with open(not_found_path, "w", encoding="utf-8") as nf:
            nf.write("# Tracks that could not be copied\n\n")
            for e in errors:
                nf.write(f"[{e['idx']}] {e['artist']} - {e['title']}: {e['error']}\n")

    return copied, len(errors), errors


# ═══════════════════════════════════════════════════════════════════════
# CLI
# ═══════════════════════════════════════════════════════════════════════


def main():
    parser = argparse.ArgumentParser(
        description="Extract music from a classic iPod and prepare for Spotify import.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Examples:
  python ipod_extract.py D:
  python ipod_extract.py D: --output "./My Music" --filter classical
  python ipod_extract.py D: --keywords "jazz,blues,soul"
  python ipod_extract.py D: --list-playlists
  python ipod_extract.py D: --playlist "90s Music" --output ./export
  python ipod_extract.py D: --dry-run
        """,
    )
    parser.add_argument(
        "drive",
        help="iPod drive letter or mount point (e.g., D: or /mnt/ipod)",
    )
    parser.add_argument(
        "--output", "-o",
        default=None,
        help="Destination folder for exported files and CSV. "
             "Default: ./iPod_Export",
    )
    parser.add_argument(
        "--filter", "-f",
        choices=["classical"],
        default=None,
        help="Use a built-in genre filter (currently: 'classical').",
    )
    parser.add_argument(
        "--keywords", "-k",
        default=None,
        help="Comma-separated keywords to match against track metadata.",
    )
    parser.add_argument(
        "--playlist", "-p",
        default=None,
        help="Export only tracks from a specific playlist (case-insensitive match).",
    )
    parser.add_argument(
        "--list-playlists",
        action="store_true",
        help="List all playlists on the iPod and exit.",
    )
    parser.add_argument(
        "--list-genres",
        action="store_true",
        help="List all genres on the iPod (with counts) and exit.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show what would be exported without copying any files.",
    )
    parser.add_argument(
        "--csv-only",
        action="store_true",
        help="Generate the CSV without copying audio files.",
    )

    args = parser.parse_args()

    # Locate iTunesDB
    drive = args.drive.rstrip("/\\")
    db_path = os.path.join(drive, "iPod_Control", "iTunes", "iTunesDB")
    if not os.path.isfile(db_path):
        print(f"ERROR: iTunesDB not found at {db_path}")
        print(f"Make sure {drive} is a mounted iPod in disk mode.")
        sys.exit(1)

    print(f"Parsing iTunesDB at {db_path}...")
    tracks, playlists, track_map = parse_itunesdb(db_path)
    print(f"Found {len(tracks)} tracks and {len(playlists)} playlists.\n")

    # ── List modes ────────────────────────────────────────────────────
    if args.list_playlists:
        print("Playlists on this iPod:")
        print(f"{'Name':<45} {'Tracks':>6}")
        print("-" * 53)
        for pl in playlists:
            print(f"  {pl['name']:<43} {pl['track_count']:>6}")
        return

    if args.list_genres:
        genres = Counter(
            (t.get("genre") or "(No genre tag)").strip() for t in tracks
        )
        print("Genres on this iPod:")
        print(f"{'Genre':<35} {'Count':>6}")
        print("-" * 43)
        for g, c in genres.most_common():
            print(f"  {g:<33} {c:>6}")
        return

    # ── Filter tracks ─────────────────────────────────────────────────
    selected = tracks  # default: all

    if args.playlist:
        # Find playlist by name (case-insensitive)
        target_pl = None
        for pl in playlists:
            if pl["name"].lower() == args.playlist.lower():
                target_pl = pl
                break
        if not target_pl:
            # Try partial match
            for pl in playlists:
                if args.playlist.lower() in pl["name"].lower():
                    target_pl = pl
                    break
        if not target_pl:
            print(f"ERROR: Playlist '{args.playlist}' not found.")
            print("Use --list-playlists to see available playlists.")
            sys.exit(1)
        selected = [track_map[tid] for tid in target_pl["track_ids"] if tid in track_map]
        print(f"Playlist '{target_pl['name']}': {len(selected)} tracks.\n")

    if args.filter == "classical":
        selected = [t for t in selected if matches_classical_filter(t)]
        print(f"Classical filter matched {len(selected)} tracks.\n")

    if args.keywords:
        kw_list = [k.strip() for k in args.keywords.split(",") if k.strip()]
        selected = [t for t in selected if matches_keywords(t, kw_list)]
        print(f"Keyword filter matched {len(selected)} tracks.\n")

    if not selected:
        print("No tracks matched the filter criteria.")
        sys.exit(0)

    # ── Export ─────────────────────────────────────────────────────────
    output_dir = args.output or os.path.join(".", "iPod_Export")

    if args.csv_only:
        # Generate CSV without copying files
        os.makedirs(output_dir, exist_ok=True)
        csv_path = os.path.join(output_dir, "tracks_for_spotify.csv")
        with open(csv_path, "w", newline="", encoding="utf-8") as csvf:
            writer = csv.writer(csvf)
            writer.writerow(["#", "Artist", "Title", "Album", "Genre", "Composer", "Spotify Search Query"])
            for idx, t in enumerate(selected, 1):
                artist = (t.get("artist") or "Unknown Artist").strip()
                title = (t.get("title") or "Unknown Title").strip()
                album = (t.get("album") or "").strip()
                genre = (t.get("genre") or "").strip()
                composer = (t.get("composer") or "").strip()
                query = f"track:{title} artist:{artist}"
                writer.writerow([idx, artist, title, album, genre, composer, query])
        print(f"CSV saved to: {csv_path}")
        print(f"Tracks listed: {len(selected)}")
    else:
        print(f"Exporting {len(selected)} tracks to: {output_dir}\n")
        copied, err_count, errors = export_tracks(
            selected, drive, output_dir, dry_run=args.dry_run
        )
        print(f"\n{'=' * 60}")
        if args.dry_run:
            print(f"DRY RUN complete. {len(selected)} tracks would be exported.")
        else:
            print(f"DONE.")
            print(f"  Tracks exported:  {copied}")
            print(f"  Errors/missing:   {err_count}")
            csv_path = os.path.join(output_dir, "tracks_for_spotify.csv")
            print(f"  CSV saved to:     {csv_path}")
            print(f"  Files saved to:   {output_dir}")
            if errors:
                nf_path = os.path.join(output_dir, "not_found.txt")
                print(f"  Not-found log:    {nf_path}")


if __name__ == "__main__":
    main()


