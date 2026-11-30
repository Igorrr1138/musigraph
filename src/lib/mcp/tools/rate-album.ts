import { createClient } from "@supabase/supabase-js";
import { defineTool, type ToolContext } from "@lovable.dev/mcp-js";
import { z } from "zod";

const MB_USER_AGENT = "DeepCut/0.1 ( https://github.com/Igorrr1138/musigraph )";

function supabaseForUser(ctx: ToolContext) {
  return createClient(
    process.env.SUPABASE_URL!,
    process.env.SUPABASE_PUBLISHABLE_KEY!,
    {
      global: { headers: { Authorization: `Bearer ${ctx.getToken()}` } },
      auth: { persistSession: false, autoRefreshToken: false },
    },
  );
}

interface MbReleaseGroup {
  id: string;
  title: string;
  "artist-credit"?: Array<{ name?: string; joinphrase?: string; artist?: { id?: string; name?: string } }>;
}

export default defineTool({
  name: "rate_album",
  title: "Rate an album",
  description:
    "Create or update an album rating (1-10) for the signed-in user. Takes the MusicBrainz release-group MBID from `search_music`; title and artist are read from MusicBrainz.",
  inputSchema: {
    album_mbid: z.string().uuid().describe("MusicBrainz release-group MBID."),
    rating: z.number().int().min(1).max(10),
  },
  annotations: { readOnlyHint: false, idempotentHint: true, openWorldHint: false },
  handler: async (input, ctx) => {
    if (!ctx.isAuthenticated()) {
      return {
        content: [{ type: "text", text: "Not authenticated." }],
        isError: true,
      };
    }

    // Only MusicBrainz (CC0) metadata is stored, never Deezer content.
    const res = await fetch(
      `https://musicbrainz.org/ws/2/release-group/${input.album_mbid}?inc=artist-credits&fmt=json`,
      { headers: { "User-Agent": MB_USER_AGENT, Accept: "application/json" } },
    );
    if (!res.ok) {
      return {
        content: [{ type: "text", text: `MusicBrainz lookup failed (${res.status}).` }],
        isError: true,
      };
    }
    const group = (await res.json()) as MbReleaseGroup;
    const credit = group["artist-credit"] ?? [];
    const artistName = credit.map((c) => `${c.name ?? c.artist?.name ?? ""}${c.joinphrase ?? ""}`).join("").trim();
    const artistMbid = credit[0]?.artist?.id ?? null;

    const sb = supabaseForUser(ctx);
    const { data, error } = await sb
      .from("album_ratings")
      .upsert(
        {
          user_id: ctx.getUserId(),
          album_deezer_id: group.id, // historical column name; holds the release-group MBID
          album_mbid: group.id,
          artist_deezer_id: artistMbid, // historical column name; holds the artist MBID
          album_title: group.title,
          artist_name: artistName || null,
          rating: input.rating,
          cover_url: `https://coverartarchive.org/release-group/${group.id}/front-500`,
          rated_at: new Date().toISOString(),
        },
        { onConflict: "user_id,album_deezer_id" },
      )
      .select()
      .single();
    if (error) {
      return {
        content: [{ type: "text", text: error.message }],
        isError: true,
      };
    }
    return {
      content: [
        {
          type: "text",
          text: `Rated "${group.title}"${artistName ? ` by ${artistName}` : ""}: ${input.rating}/10`,
        },
      ],
      structuredContent: { rating: data },
    };
  },
});
