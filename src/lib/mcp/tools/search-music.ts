import { defineTool } from "@lovable.dev/mcp-js";
import { z } from "zod";

// MusicBrainz asks every client for a descriptive User-Agent with a contact URL.
const MB_USER_AGENT = "DeepCut/0.1 ( https://github.com/Igorrr1138/musigraph )";

type MbArtistCredit = Array<{ name?: string; artist?: { id?: string; name?: string } }>;

interface MbSearchResponse {
  artists?: Array<{ id: string; name: string; country?: string; type?: string; disambiguation?: string }>;
  "release-groups"?: Array<{
    id: string;
    title: string;
    "first-release-date"?: string;
    "primary-type"?: string;
    "artist-credit"?: MbArtistCredit;
  }>;
  recordings?: Array<{
    id: string;
    title: string;
    length?: number;
    "artist-credit"?: MbArtistCredit;
    releases?: Array<{ title?: string; "release-group"?: { id?: string } }>;
  }>;
}

const creditName = (c?: MbArtistCredit) => (c ?? []).map((a) => a.name ?? a.artist?.name ?? "").join(" ").trim() || undefined;

export default defineTool({
  name: "search_music",
  title: "Search music",
  description:
    "Search MusicBrainz (the open catalog SoundVault is built on) for artists, albums or tracks. Album results include the release-group MBID that `rate_album` needs.",
  inputSchema: {
    query: z.string().min(1).describe("Search text."),
    type: z
      .enum(["artist", "album", "track"])
      .default("album")
      .describe("What to search for."),
    limit: z.number().int().min(1).max(25).default(10),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: true },
  handler: async ({ query, type, limit }) => {
    const entity = type === "artist" ? "artist" : type === "album" ? "release-group" : "recording";
    const url = `https://musicbrainz.org/ws/2/${entity}?query=${encodeURIComponent(query)}&limit=${limit}&fmt=json`;
    const res = await fetch(url, { headers: { "User-Agent": MB_USER_AGENT, Accept: "application/json" } });
    if (!res.ok) {
      return {
        content: [{ type: "text", text: `MusicBrainz error: ${res.status}${res.status === 503 ? " (rate limited, try again in a moment)" : ""}` }],
        isError: true,
      };
    }
    const json = (await res.json()) as MbSearchResponse;
    const results =
      type === "artist"
        ? (json.artists ?? []).map((a) => ({
            mbid: a.id,
            title: a.name,
            country: a.country,
            kind: a.type,
            note: a.disambiguation || undefined,
          }))
        : type === "album"
          ? (json["release-groups"] ?? []).map((g) => ({
              mbid: g.id,
              title: g.title,
              artist: creditName(g["artist-credit"]),
              year: g["first-release-date"]?.slice(0, 4),
              kind: g["primary-type"],
              cover: `https://coverartarchive.org/release-group/${g.id}/front-250`,
            }))
          : (json.recordings ?? []).map((r) => ({
              mbid: r.id,
              title: r.title,
              artist: creditName(r["artist-credit"]),
              album: r.releases?.[0]?.title,
              album_mbid: r.releases?.[0]?.["release-group"]?.id,
              seconds: r.length ? Math.round(r.length / 1000) : undefined,
            }));
    return {
      content: [{ type: "text", text: JSON.stringify(results) }],
      structuredContent: { results },
    };
  },
});
