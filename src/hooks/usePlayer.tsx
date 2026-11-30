import { createContext, useCallback, useContext, useMemo, useRef, useState, type ReactNode } from 'react';
import { resolveDeezerArtistId, resolveDeezerTrackId, type DeezerTarget } from '@/lib/deezerLive';

/**
 * Playback through the official Deezer widget.
 *
 * The app keeps MusicBrainz as its source of truth (tracks, albums, ratings
 * are keyed by MBIDs). To play something we resolve the matching Deezer ID
 * live in the browser (ISRC first, then search) and hand it to the widget
 * rendered in the PlaybackBar. Play/pause/seek happen inside the widget;
 * listeners without a Deezer session hear 30-second previews.
 * Nothing from Deezer is stored.
 */

export interface PlayerTrack {
  id: string;
  title: string;
  position: number;
  /** milliseconds (MusicBrainz convention) */
  length?: number;
  isrc?: string | null;
}

export type PlayerStatus = 'idle' | 'resolving' | 'ready' | 'not_found';

interface PlayerState {
  status: PlayerStatus;
  /** What the Deezer widget is showing. */
  target: DeezerTarget | null;
  currentTrack: PlayerTrack | null;
  currentAlbumMbid: string | null;
  artistName: string | null;
  albumTitle: string | null;
  /** Set when an artist's top tracks are playing. */
  artistMbid: string | null;
  tracks: PlayerTrack[];
  /** True while something is loaded in the widget. */
  isPlaying: boolean;
  hasNext: boolean;
  hasPrev: boolean;
  playTrack: (
    track: PlayerTrack,
    albumMbid: string,
    artistName?: string,
    albumTitle?: string,
    allTracks?: PlayerTrack[],
  ) => void;
  playArtist: (artist: { name: string; mbid?: string | null; deezerId?: string | number | null }) => void;
  nextTrack: () => void;
  prevTrack: () => void;
  close: () => void;
}

const noop = () => {};

const defaultState: PlayerState = {
  status: 'idle',
  target: null,
  currentTrack: null,
  currentAlbumMbid: null,
  artistName: null,
  albumTitle: null,
  artistMbid: null,
  tracks: [],
  isPlaying: false,
  hasNext: false,
  hasPrev: false,
  playTrack: noop,
  playArtist: noop,
  nextTrack: noop,
  prevTrack: noop,
  close: noop,
};

const PlayerContext = createContext<PlayerState | null>(null);

// eslint-disable-next-line react-refresh/only-export-components
export function usePlayer(): PlayerState {
  return useContext(PlayerContext) ?? defaultState;
}

export function PlayerProvider({ children }: { children: ReactNode }) {
  const [status, setStatus] = useState<PlayerStatus>('idle');
  const [target, setTarget] = useState<DeezerTarget | null>(null);
  const [currentTrack, setCurrentTrack] = useState<PlayerTrack | null>(null);
  const [currentAlbumMbid, setCurrentAlbumMbid] = useState<string | null>(null);
  const [artistName, setArtistName] = useState<string | null>(null);
  const [albumTitle, setAlbumTitle] = useState<string | null>(null);
  const [artistMbid, setArtistMbid] = useState<string | null>(null);
  const [tracks, setTracks] = useState<PlayerTrack[]>([]);

  // Each play request gets a ticket; late answers for older requests are ignored.
  const ticketRef = useRef(0);

  const playTrack = useCallback<PlayerState['playTrack']>(
    (track, albumMbid, artist, album, allTracks) => {
      const ticket = ++ticketRef.current;
      setCurrentTrack(track);
      setCurrentAlbumMbid(albumMbid);
      setArtistName(artist ?? null);
      setAlbumTitle(album ?? null);
      setArtistMbid(null);
      if (allTracks) setTracks(allTracks);
      setStatus('resolving');

      void resolveDeezerTrackId({
        title: track.title,
        artist,
        album,
        isrc: track.isrc ?? null,
        durationSec: track.length ? Math.round(track.length / 1000) : null,
      }).then((id) => {
        if (ticket !== ticketRef.current) return;
        if (id) {
          setTarget({ kind: 'track', id });
          setStatus('ready');
        } else {
          setTarget(null);
          setStatus('not_found');
        }
      });
    },
    [],
  );

  const playArtist = useCallback<PlayerState['playArtist']>(({ name, mbid, deezerId }) => {
    const ticket = ++ticketRef.current;
    setCurrentTrack(null);
    setCurrentAlbumMbid(null);
    setAlbumTitle(null);
    setTracks([]);
    setArtistName(name);
    setArtistMbid(mbid ?? null);
    setStatus('resolving');

    void resolveDeezerArtistId(name, deezerId).then((id) => {
      if (ticket !== ticketRef.current) return;
      if (id) {
        setTarget({ kind: 'artist', id });
        setStatus('ready');
      } else {
        setTarget(null);
        setStatus('not_found');
      }
    });
  }, []);

  const index = currentTrack ? tracks.findIndex((t) => t.position === currentTrack.position) : -1;
  const hasNext = index >= 0 && index < tracks.length - 1;
  const hasPrev = index > 0;

  const step = useCallback(
    (dir: 1 | -1) => {
      if (!currentTrack || !currentAlbumMbid) return;
      const i = tracks.findIndex((t) => t.position === currentTrack.position);
      const next = tracks[i + dir];
      if (next) playTrack(next, currentAlbumMbid, artistName ?? undefined, albumTitle ?? undefined);
    },
    [currentTrack, currentAlbumMbid, tracks, artistName, albumTitle, playTrack],
  );

  const nextTrack = useCallback(() => step(1), [step]);
  const prevTrack = useCallback(() => step(-1), [step]);

  const close = useCallback(() => {
    ticketRef.current++;
    setStatus('idle');
    setTarget(null);
    setCurrentTrack(null);
    setCurrentAlbumMbid(null);
    setArtistName(null);
    setAlbumTitle(null);
    setArtistMbid(null);
    setTracks([]);
  }, []);

  const value = useMemo<PlayerState>(
    () => ({
      status,
      target,
      currentTrack,
      currentAlbumMbid,
      artistName,
      albumTitle,
      artistMbid,
      tracks,
      isPlaying: status === 'ready',
      hasNext,
      hasPrev,
      playTrack,
      playArtist,
      nextTrack,
      prevTrack,
      close,
    }),
    [status, target, currentTrack, currentAlbumMbid, artistName, albumTitle, artistMbid, tracks, hasNext, hasPrev,
     playTrack, playArtist, nextTrack, prevTrack, close],
  );

  return <PlayerContext.Provider value={value}>{children}</PlayerContext.Provider>;
}
