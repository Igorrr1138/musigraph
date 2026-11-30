import { useCallback, useEffect, useRef, useState } from "react";
import { Link } from "react-router-dom";
import {
  SkipForward,
  SkipBack,
  Mic,
  MicOff,
  Image as ImageIcon,
  Star,
  X,
  Loader2,
} from "@/components/icons";
import { usePlayer } from "@/hooks/usePlayer";
import { useVoiceAssistant } from "@/hooks/useVoiceAssistant";
import { useTheme } from "@/hooks/useTheme";
import { useArtistImage } from "@/hooks/useArtistImage";
import { cn } from "@/lib/utils";
import { cleanTrackTitle } from "@/lib/cleanMetadata";
import { AddToPlaylistButton } from "@/components/music/AddToPlaylistButton";
import { useAuth } from "@/hooks/useAuth";
import { supabase } from "@/integrations/supabase/client";
import { toast } from "@/hooks/use-toast";
import type { DeezerTrack } from "@/lib/deezer";
import { findArtistMbid, coverArtArchiveReleaseGroupUrl } from "@/lib/musicbrainz";
import { emitTrackRating, onTrackRating } from "@/lib/ratingEvents";
import { deezerArtistImageUrl, deezerWebUrl, deezerWidgetSrc } from "@/lib/deezerLive";

const noop = () => {};

/**
 * Global playback bar. Audio comes from the official Deezer widget embedded
 * in the centre column (30-second previews without a Deezer session); the bar
 * around it keeps our own features: cover + links, add to playlist, the 1–10
 * rating scale and voice rating. Prev/next step through the album tracklist.
 */
export function PlaybackBar() {
  const {
    status,
    target,
    currentTrack,
    currentAlbumMbid,
    artistName,
    albumTitle,
    artistMbid: playingArtistMbid,
    hasNext,
    hasPrev,
    nextTrack,
    prevTrack,
    close,
  } = usePlayer();
  const { theme } = useTheme();
  const { user } = useAuth();

  const [rating, setRating] = useState<number | null>(null);
  const [hoverRating, setHoverRating] = useState<number | null>(null);
  const [artistMbid, setArtistMbid] = useState<string | null>(null);
  const [coverError, setCoverError] = useState(false);
  const [isRatingOpen, setIsRatingOpen] = useState(false);
  const [cursorY, setCursorY] = useState<number | null>(null);
  const ratingBarRef = useRef<HTMLDivElement | null>(null);
  const ratingContainerRef = useRef<HTMLDivElement | null>(null);

  const isArtistMode = target?.kind === "artist" || (!currentTrack && !!artistName);
  const { imageUrl: fallbackArtistImage } = useArtistImage(isArtistMode ? artistName : null);

  // The user's rating for the current track
  useEffect(() => {
    if (!user || !currentTrack || !currentAlbumMbid) {
      setRating(null);
      return;
    }
    let cancelled = false;
    supabase
      .from("track_ratings")
      .select("rating")
      .eq("user_id", user.id)
      .eq("album_deezer_id", currentAlbumMbid)
      .eq("track_position", currentTrack.position)
      .maybeSingle()
      .then(({ data }) => {
        if (!cancelled) setRating(data?.rating ?? null);
      });
    return () => {
      cancelled = true;
    };
  }, [user, currentTrack, currentAlbumMbid]);

  useEffect(() => {
    return onTrackRating(({ albumId, trackPosition, rating: r }) => {
      if (!currentTrack || !currentAlbumMbid) return;
      if (albumId === currentAlbumMbid && trackPosition === currentTrack.position) {
        setRating((prev) => (prev === r ? prev : r));
      }
    });
  }, [currentTrack, currentAlbumMbid]);

  // Resolve the artist MBID so the bar can link back to the artist page.
  useEffect(() => {
    setArtistMbid(playingArtistMbid);
    if (playingArtistMbid || !artistName) return;
    let cancelled = false;
    findArtistMbid("", artistName).then((mbid) => {
      if (!cancelled) setArtistMbid(mbid);
    });
    return () => {
      cancelled = true;
    };
  }, [artistName, playingArtistMbid, currentAlbumMbid]);

  useEffect(() => setCoverError(false), [currentAlbumMbid, target]);

  const coverUrl = currentAlbumMbid
    ? coverArtArchiveReleaseGroupUrl(currentAlbumMbid, 250)
    : target?.kind === "artist"
      ? deezerArtistImageUrl(target.id, "medium")
      : fallbackArtistImage;

  const computeRatingFromEvent = useCallback((clientY: number): number => {
    const el = ratingBarRef.current;
    if (!el) return 0;
    const rect = el.getBoundingClientRect();
    const ratio = Math.min(1, Math.max(0, (rect.bottom - clientY) / rect.height));
    return Math.max(1, Math.min(10, Math.round(ratio * 10) || 1));
  }, []);

  const saveRating = useCallback(
    async (value: number) => {
      if (!user) {
        toast({ title: "Sign in to rate tracks", variant: "destructive" });
        return;
      }
      if (!currentTrack || !currentAlbumMbid) return;
      const prev = rating;
      setRating(value);
      emitTrackRating({ albumId: currentAlbumMbid, trackPosition: currentTrack.position, rating: value });
      const { error } = await supabase.from("track_ratings").upsert(
        {
          user_id: user.id,
          album_deezer_id: currentAlbumMbid,
          track_deezer_id: currentTrack.id ? String(currentTrack.id) : null,
          track_position: currentTrack.position,
          track_title: currentTrack.title,
          rating: value,
          rated_at: new Date().toISOString(),
        },
        { onConflict: "user_id,album_deezer_id,track_position" },
      );
      if (error) {
        setRating(prev);
        toast({ title: "Could not save rating", description: error.message, variant: "destructive" });
      }
    },
    [user, currentTrack, currentAlbumMbid, rating],
  );

  // Volume lives inside the Deezer widget, so voice rating cannot duck it.
  const {
    enabled: voiceOn,
    voiceState,
    toggle: toggleVoice,
  } = useVoiceAssistant({
    onRatingDetected: (r) => {
      void saveRating(r);
    },
    onDuckVolume: noop,
    hasActiveTrack: !!currentTrack,
  });

  // Close the rating popover on outside click
  useEffect(() => {
    if (!isRatingOpen) return;
    const handleDown = (e: MouseEvent) => {
      if (ratingContainerRef.current && !ratingContainerRef.current.contains(e.target as Node)) {
        setIsRatingOpen(false);
        setHoverRating(null);
        setCursorY(null);
      }
    };
    document.addEventListener("mousedown", handleDown);
    return () => document.removeEventListener("mousedown", handleDown);
  }, [isRatingOpen]);

  if (status === "idle") return null;

  const title = currentTrack ? cleanTrackTitle(currentTrack.title) : artistName ? `${artistName} — top tracks` : "";
  const searchQuery = [artistName, currentTrack?.title].filter(Boolean).join(" ");
  const widgetSrc = target ? deezerWidgetSrc(target, theme === "dark" ? "dark" : "light") : null;

  const trackForPlaylist = currentTrack
    ? ({
        id: currentTrack.id,
        title: currentTrack.title,
        duration: currentTrack.length ? Math.round(currentTrack.length / 1000) : undefined,
      } as unknown as DeezerTrack)
    : null;

  return (
    <div className="fixed bottom-0 left-0 right-0 z-50 bg-background border-t border-ink">
      <div className="px-4 py-2 grid grid-cols-[minmax(0,1fr)_auto] lg:grid-cols-[minmax(0,1fr)_minmax(360px,520px)_minmax(0,1fr)] items-center gap-3">
        {/* LEFT: cover + meta + add */}
        <div className="flex items-center justify-between gap-4 min-w-0">
          <div className="flex items-center gap-3 min-w-0">
            <div className="w-12 h-12 bg-secondary border border-border flex items-center justify-center flex-shrink-0 overflow-hidden">
              {coverUrl && !coverError ? (
                <img
                  src={coverUrl}
                  alt={albumTitle ?? artistName ?? "Cover"}
                  className="w-full h-full object-cover"
                  onError={() => setCoverError(true)}
                  loading="lazy"
                />
              ) : (
                <ImageIcon className="w-4 h-4 text-muted-foreground" />
              )}
            </div>
            <div className="min-w-0">
              <p className="font-display uppercase text-[12px] leading-[1.3] truncate" title={title}>
                {title}
              </p>
              {(artistName || albumTitle) && (
                <div className="flex items-center gap-1 text-[11px] leading-[1.3] uppercase text-muted-foreground mt-1 min-w-0 font-display">
                  {artistName && artistMbid ? (
                    <Link
                      to={`/artist/${artistMbid}`}
                      title={artistName}
                      className="truncate min-w-0 hover:text-foreground transition-colors"
                    >
                      {artistName}
                    </Link>
                  ) : artistName ? (
                    <span className="truncate min-w-0 flex-[1_1_0%]" title={artistName}>
                      {artistName}
                    </span>
                  ) : null}
                  {artistName && albumTitle ? <span className="flex-shrink-0">•</span> : null}
                  {albumTitle && currentAlbumMbid ? (
                    <Link
                      to={`/album/${currentAlbumMbid}?artistId=${artistMbid ?? ""}&artistName=${encodeURIComponent(artistName ?? "")}`}
                      title={albumTitle}
                      className="truncate min-w-0 flex-[1_1_0%] hover:text-foreground transition-colors"
                    >
                      {albumTitle}
                    </Link>
                  ) : albumTitle ? (
                    <span className="truncate min-w-0 flex-[1_1_0%]" title={albumTitle}>
                      {albumTitle}
                    </span>
                  ) : null}
                </div>
              )}
            </div>
          </div>
          {trackForPlaylist && (
            <div className="hidden xl:flex items-center gap-3 flex-shrink-0">
              <AddToPlaylistButton
                track={trackForPlaylist}
                artistName={artistName ?? undefined}
                albumTitle={albumTitle ?? undefined}
                albumDeezerId={currentAlbumMbid ?? undefined}
              />
              <span className="caption-tech leading-none">
                add song to
                <br />
                playlist
              </span>
            </div>
          )}
        </div>

        {/* CENTER: prev · Deezer widget · next */}
        <div className="order-last col-span-2 lg:order-none lg:col-span-1 flex items-center gap-3 min-w-0">
          <button
            onClick={prevTrack}
            disabled={!hasPrev}
            aria-label="Previous track"
            className="hover:opacity-70 transition-opacity disabled:opacity-25 disabled:cursor-default"
          >
            <SkipBack className="w-5 h-5" weight="fill" />
          </button>

          <div className="relative h-[92px] flex-1 min-w-0 border border-border bg-secondary">
            {status === "ready" && widgetSrc ? (
              <iframe
                key={widgetSrc}
                title="Deezer player"
                src={widgetSrc}
                className="absolute inset-0 h-full w-full border-0"
                allow="autoplay; encrypted-media; clipboard-write"
              />
            ) : status === "resolving" ? (
              <div className="absolute inset-0 flex items-center justify-center gap-2 caption-tech">
                <Loader2 className="w-4 h-4 animate-spin" /> Finding it on Deezer…
              </div>
            ) : (
              <div className="absolute inset-0 flex flex-col items-center justify-center gap-1 px-3 text-center">
                <span className="caption-tech">Not available on Deezer</span>
                {searchQuery && (
                  <a
                    href={`https://www.deezer.com/search/${encodeURIComponent(searchQuery)}`}
                    target="_blank"
                    rel="noreferrer"
                    className="caption-tech underline hover:text-foreground"
                  >
                    Search on deezer.com
                  </a>
                )}
              </div>
            )}
          </div>

          <button
            onClick={nextTrack}
            disabled={!hasNext}
            aria-label="Next track"
            className="hover:opacity-70 transition-opacity disabled:opacity-25 disabled:cursor-default"
          >
            <SkipForward className="w-5 h-5" weight="fill" />
          </button>
        </div>

        {/* RIGHT: rating + voice + close */}
        <div className="flex items-start justify-end gap-6 pr-1">
          {currentTrack && (
            <div ref={ratingContainerRef} className="relative flex flex-col items-center">
              <button
                onClick={() => setIsRatingOpen((v) => !v)}
                className={cn(
                  "flex items-center gap-2 text-foreground hover:opacity-70 transition-opacity",
                  isRatingOpen && "text-primary",
                )}
                aria-label={isRatingOpen ? "Hide rating scale" : "Rate this track"}
                aria-expanded={isRatingOpen}
                title={user ? `Rate this track (${rating ?? "–"}/10)` : "Sign in to rate"}
              >
                <Star className="w-5 h-5" weight={rating ? "fill" : "regular"} />
                <span className="numeric text-[13px]">{rating ? String(rating).padStart(2, "0") : "–"}</span>
              </button>
              <span className="caption-tech mt-1.5 hidden md:inline">Rating</span>

              {isRatingOpen && (
                <div className="absolute bottom-full left-1/2 -translate-x-1/2 mb-3 p-3 bg-background border border-ink z-50 flex flex-col items-center gap-2 min-w-[44px]">
                  <div
                    ref={ratingBarRef}
                    role="slider"
                    aria-label="Rate this track"
                    aria-valuemin={1}
                    aria-valuemax={10}
                    aria-valuenow={rating ?? 0}
                    aria-orientation="vertical"
                    tabIndex={0}
                    onClick={(e) => saveRating(computeRatingFromEvent(e.clientY))}
                    onMouseMove={(e) => {
                      setHoverRating(computeRatingFromEvent(e.clientY));
                      const rect = e.currentTarget.getBoundingClientRect();
                      setCursorY(e.clientY - rect.top);
                    }}
                    onMouseLeave={() => {
                      setHoverRating(null);
                      setCursorY(null);
                    }}
                    onKeyDown={(e) => {
                      if (e.key === "ArrowUp") saveRating(Math.min(10, (rating ?? 0) + 1));
                      else if (e.key === "ArrowDown") saveRating(Math.max(1, (rating ?? 1) - 1));
                    }}
                    className="relative h-28 w-1.5 bg-border cursor-pointer focus:outline-none focus:ring-1 focus:ring-foreground"
                  >
                    <div
                      className="absolute inset-x-0 bottom-0 bg-primary transition-all duration-150"
                      style={{
                        height: `${((hoverRating ?? rating ?? 0) / 10) * 100}%`,
                        opacity: hoverRating !== null ? 0.6 : 1,
                      }}
                    />
                    {hoverRating !== null && cursorY !== null && (
                      <span
                        className="numeric pointer-events-none absolute left-4 -translate-y-1/2 border border-ink bg-background px-1.5 py-0.5 text-xs"
                        style={{ top: cursorY }}
                      >
                        {hoverRating}
                      </span>
                    )}
                  </div>
                </div>
              )}
            </div>
          )}

          {currentTrack && (
            <button
              onClick={toggleVoice}
              className="relative hidden sm:flex flex-col items-center text-foreground hover:opacity-70 transition-opacity"
              aria-label="Toggle voice control"
            >
              <div className="flex items-center gap-1">
                {voiceOn ? (
                  <Mic className={cn("w-5 h-5 text-primary", voiceState === "active" && "animate-pulse")} />
                ) : (
                  <MicOff className="w-5 h-5" />
                )}
                <span className="font-display uppercase text-[13px] leading-none">
                  {voiceOn ? (voiceState === "active" ? "Listening…" : "On") : "Off"}
                </span>
              </div>
              <span className="caption-tech mt-1.5 whitespace-nowrap hidden md:inline">
                {voiceOn ? 'Say "wake up" then 1–10' : "Voice control"}
              </span>
            </button>
          )}

          <div className="flex flex-col items-center">
            {target && (
              <a
                href={deezerWebUrl(target)}
                target="_blank"
                rel="noreferrer"
                className="caption-tech hover:text-foreground whitespace-nowrap"
                title="Open on Deezer"
              >
                Deezer ↗
              </a>
            )}
            <button
              onClick={close}
              aria-label="Close player"
              className="mt-1.5 text-muted-foreground hover:text-foreground transition-colors"
            >
              <X className="w-4 h-4" />
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}
