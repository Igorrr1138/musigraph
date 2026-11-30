/**
 * Credits for every external data source, as their terms require:
 * MusicBrainz (core data CC0, genres/tags CC BY-NC-SA 3.0), Last.fm,
 * Discogs ("Data provided by Discogs"), Wikidata (CC0), Cover Art Archive,
 * and Deezer for artwork and the playback widget. Non-commercial use only.
 */
const LINK = 'underline-offset-4 hover:text-foreground hover:underline';

export function DataAttribution() {
  return (
    <footer className="border-t border-border px-6 py-5">
      <p className="caption-tech leading-relaxed">
        Data:{' '}
        <a className={LINK} href="https://musicbrainz.org" target="_blank" rel="noreferrer">MusicBrainz</a>{' '}
        (core data{' '}
        <a className={LINK} href="https://creativecommons.org/publicdomain/zero/1.0/" target="_blank" rel="noreferrer">CC0</a>,
        genres &amp; tags{' '}
        <a className={LINK} href="https://creativecommons.org/licenses/by-nc-sa/3.0/" target="_blank" rel="noreferrer">CC BY-NC-SA 3.0</a>)
        {' · '}
        <a className={LINK} href="https://www.last.fm" target="_blank" rel="noreferrer">Last.fm</a> (tags, listeners, biographies)
        {' · '}
        <a className={LINK} href="https://www.discogs.com" target="_blank" rel="noreferrer">Data provided by Discogs</a>
        {' · '}
        <a className={LINK} href="https://www.wikidata.org" target="_blank" rel="noreferrer">Wikidata</a> (CC0)
        {' · '}
        Covers:{' '}
        <a className={LINK} href="https://coverartarchive.org" target="_blank" rel="noreferrer">Cover Art Archive</a>
        {' · '}
        Artist pictures &amp; previews:{' '}
        <a className={LINK} href="https://www.deezer.com" target="_blank" rel="noreferrer">Deezer</a>.
        {' '}Non-commercial demo — nothing from Deezer is stored.
      </p>
    </footer>
  );
}
