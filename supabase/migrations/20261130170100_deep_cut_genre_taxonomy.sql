-- =====================================================================
-- Deep cut · genre taxonomy seed: 12 genres > 94 subgenres > 85 micro-genres
-- Paths use underscores ("rock.post_punk"), URL slugs use hyphens
-- ("post-punk"). Aliases map spellings from MusicBrainz, Last.fm and
-- Discogs onto the taxonomy. Idempotent: safe to run more than once.
-- =====================================================================
with t(path, name, mb_tag) as (values
  -- level 1
  ('rock','Rock',null), ('metal','Metal',null), ('electronic','Electronic',null), ('hip_hop','Hip-Hop','hip hop'),
  ('pop','Pop',null), ('jazz','Jazz',null), ('rnb_soul','R&B / Soul','soul'), ('folk_acoustic','Folk / Acoustic','folk'),
  ('country','Country',null), ('reggae','Reggae',null), ('classical','Classical',null), ('experimental','Experimental',null),
  -- rock
  ('rock.alternative_rock','Alternative rock',null), ('rock.indie_rock','Indie rock',null), ('rock.hard_rock','Hard rock',null),
  ('rock.progressive_rock','Progressive rock',null), ('rock.psychedelic_rock','Psychedelic rock',null), ('rock.punk_rock','Punk rock','punk'),
  ('rock.post_punk','Post-punk',null), ('rock.post_rock','Post-rock',null), ('rock.art_rock','Art rock',null),
  ('rock.garage_rock','Garage rock',null), ('rock.math_rock','Math rock',null), ('rock.stoner_rock','Stoner rock',null),
  ('rock.blues_rock','Blues rock',null),
  ('rock.alternative_rock.grunge','Grunge',null), ('rock.alternative_rock.britpop','Britpop',null),
  ('rock.alternative_rock.shoegaze','Shoegaze',null), ('rock.alternative_rock.gothic_rock','Gothic rock',null),
  ('rock.alternative_rock.dream_pop','Dream pop',null), ('rock.alternative_rock.noise_rock','Noise rock',null),
  ('rock.alternative_rock.post_grunge','Post-grunge',null), ('rock.alternative_rock.emo','Emo',null),
  ('rock.indie_rock.slowcore','Slowcore',null), ('rock.indie_rock.noise_pop','Noise pop',null), ('rock.indie_rock.jangle_pop','Jangle pop',null),
  ('rock.hard_rock.glam_rock','Glam rock',null), ('rock.hard_rock.arena_rock','Arena rock',null),
  ('rock.progressive_rock.krautrock','Krautrock',null), ('rock.progressive_rock.symphonic_prog','Symphonic prog',null),
  ('rock.progressive_rock.neo_prog','Neo-prog',null),
  ('rock.psychedelic_rock.acid_rock','Acid rock',null), ('rock.psychedelic_rock.space_rock','Space rock',null),
  ('rock.psychedelic_rock.neo_psychedelia','Neo-psychedelia',null),
  ('rock.punk_rock.hardcore_punk','Hardcore punk',null), ('rock.punk_rock.pop_punk','Pop punk',null), ('rock.punk_rock.ska_punk','Ska punk',null),
  ('rock.post_punk.new_wave','New wave',null), ('rock.post_punk.coldwave','Coldwave',null), ('rock.post_punk.dance_punk','Dance-punk',null),
  -- metal
  ('metal.heavy_metal','Heavy metal',null), ('metal.thrash_metal','Thrash metal',null), ('metal.groove_metal','Groove metal',null),
  ('metal.death_metal','Death metal',null), ('metal.black_metal','Black metal',null), ('metal.doom_metal','Doom metal',null),
  ('metal.power_metal','Power metal',null), ('metal.progressive_metal','Progressive metal',null), ('metal.symphonic_metal','Symphonic metal',null),
  ('metal.industrial_metal','Industrial metal',null), ('metal.metalcore','Metalcore',null), ('metal.nu_metal','Nu metal',null),
  ('metal.grindcore','Grindcore',null),
  ('metal.heavy_metal.nwobhm','NWOBHM','new wave of british heavy metal'), ('metal.heavy_metal.speed_metal','Speed metal',null),
  ('metal.thrash_metal.crossover_thrash','Crossover thrash',null),
  ('metal.death_metal.melodic_death_metal','Melodic death metal',null), ('metal.death_metal.technical_death_metal','Technical death metal',null),
  ('metal.black_metal.atmospheric_black_metal','Atmospheric black metal',null), ('metal.black_metal.symphonic_black_metal','Symphonic black metal',null),
  ('metal.doom_metal.sludge_metal','Sludge metal',null), ('metal.doom_metal.stoner_metal','Stoner metal',null), ('metal.doom_metal.funeral_doom','Funeral doom',null),
  ('metal.metalcore.deathcore','Deathcore',null), ('metal.metalcore.mathcore','Mathcore',null),
  ('metal.progressive_metal.djent','Djent',null),
  -- electronic
  ('electronic.house','House',null), ('electronic.techno','Techno',null), ('electronic.ambient','Ambient',null), ('electronic.idm','IDM',null),
  ('electronic.drum_and_bass','Drum & bass','drum and bass'), ('electronic.dubstep','Dubstep',null), ('electronic.trance','Trance',null),
  ('electronic.downtempo','Downtempo',null), ('electronic.synthwave','Synthwave',null), ('electronic.vaporwave','Vaporwave',null),
  ('electronic.electro','Electro',null), ('electronic.industrial','Industrial',null), ('electronic.breakcore','Breakcore',null),
  ('electronic.house.deep_house','Deep house',null), ('electronic.house.tech_house','Tech house',null),
  ('electronic.house.acid_house','Acid house',null), ('electronic.house.progressive_house','Progressive house',null),
  ('electronic.techno.minimal_techno','Minimal techno',null), ('electronic.techno.detroit_techno','Detroit techno',null),
  ('electronic.techno.industrial_techno','Industrial techno',null),
  ('electronic.drum_and_bass.jungle','Jungle',null), ('electronic.drum_and_bass.liquid_funk','Liquid funk',null),
  ('electronic.drum_and_bass.neurofunk','Neurofunk',null),
  ('electronic.trance.psytrance','Psytrance',null), ('electronic.trance.progressive_trance','Progressive trance',null),
  ('electronic.downtempo.trip_hop','Trip hop',null), ('electronic.downtempo.chillout','Chillout',null),
  ('electronic.synthwave.darksynth','Darksynth',null), ('electronic.industrial.ebm','EBM','electronic body music'),
  -- hip-hop
  ('hip_hop.boom_bap','Boom bap',null), ('hip_hop.trap','Trap',null), ('hip_hop.gangsta_rap','Gangsta rap',null),
  ('hip_hop.conscious_hip_hop','Conscious hip hop',null), ('hip_hop.alternative_hip_hop','Alternative hip hop',null),
  ('hip_hop.cloud_rap','Cloud rap',null), ('hip_hop.lo_fi_hip_hop','Lo-fi hip hop',null),
  ('hip_hop.instrumental_hip_hop','Instrumental hip hop',null), ('hip_hop.hardcore_hip_hop','Hardcore hip hop',null),
  ('hip_hop.trap.drill','Drill',null), ('hip_hop.gangsta_rap.g_funk','G-funk',null),
  ('hip_hop.alternative_hip_hop.abstract_hip_hop','Abstract hip hop',null),
  ('hip_hop.alternative_hip_hop.experimental_hip_hop','Experimental hip hop',null),
  -- pop
  ('pop.synth_pop','Synth-pop',null), ('pop.indie_pop','Indie pop',null), ('pop.art_pop','Art pop',null),
  ('pop.chamber_pop','Chamber pop',null), ('pop.electropop','Electropop',null), ('pop.hyperpop','Hyperpop',null),
  ('pop.j_pop','J-pop',null), ('pop.k_pop','K-pop',null),
  ('pop.indie_pop.twee_pop','Twee pop',null), ('pop.indie_pop.bedroom_pop','Bedroom pop',null),
  ('pop.chamber_pop.baroque_pop','Baroque pop',null), ('pop.j_pop.city_pop','City pop',null),
  -- jazz
  ('jazz.bebop','Bebop',null), ('jazz.cool_jazz','Cool jazz',null), ('jazz.free_jazz','Free jazz',null),
  ('jazz.fusion','Jazz fusion','jazz fusion'), ('jazz.vocal_jazz','Vocal jazz',null), ('jazz.acid_jazz','Acid jazz',null),
  ('jazz.smooth_jazz','Smooth jazz',null), ('jazz.swing','Swing',null),
  ('jazz.bebop.hard_bop','Hard bop',null), ('jazz.bebop.post_bop','Post-bop',null),
  ('jazz.fusion.jazz_funk','Jazz-funk',null), ('jazz.fusion.jazz_rock','Jazz rock',null), ('jazz.swing.big_band','Big band',null),
  -- r&b / soul
  ('rnb_soul.soul','Soul',null), ('rnb_soul.rnb','R&B','r&b'), ('rnb_soul.funk','Funk',null), ('rnb_soul.disco','Disco',null),
  ('rnb_soul.soul.neo_soul','Neo-soul','neo soul'), ('rnb_soul.soul.northern_soul','Northern soul',null), ('rnb_soul.soul.motown','Motown',null),
  ('rnb_soul.rnb.contemporary_rnb','Contemporary R&B','contemporary r&b'), ('rnb_soul.rnb.alternative_rnb','Alternative R&B','alternative r&b'),
  ('rnb_soul.funk.p_funk','P-funk',null), ('rnb_soul.funk.boogie','Boogie',null),
  ('rnb_soul.disco.nu_disco','Nu-disco',null), ('rnb_soul.disco.italo_disco','Italo disco',null),
  -- folk / acoustic
  ('folk_acoustic.indie_folk','Indie folk',null), ('folk_acoustic.singer_songwriter','Singer-songwriter',null),
  ('folk_acoustic.americana','Americana',null), ('folk_acoustic.traditional_folk','Traditional folk',null),
  ('folk_acoustic.neofolk','Neofolk',null), ('folk_acoustic.acoustic','Acoustic',null),
  ('folk_acoustic.indie_folk.freak_folk','Freak folk',null), ('folk_acoustic.indie_folk.chamber_folk','Chamber folk',null),
  ('folk_acoustic.traditional_folk.celtic_folk','Celtic folk',null),
  -- country
  ('country.bluegrass','Bluegrass',null), ('country.alt_country','Alt-country',null), ('country.outlaw_country','Outlaw country',null),
  ('country.honky_tonk','Honky tonk',null), ('country.country_pop','Country pop',null),
  ('country.bluegrass.progressive_bluegrass','Progressive bluegrass',null),
  -- reggae
  ('reggae.roots_reggae','Roots reggae',null), ('reggae.dub','Dub',null), ('reggae.ska','Ska',null),
  ('reggae.dancehall','Dancehall',null), ('reggae.lovers_rock','Lovers rock',null),
  ('reggae.ska.two_tone','2 Tone','2 tone'), ('reggae.dancehall.ragga','Ragga',null),
  -- classical
  ('classical.baroque','Baroque',null), ('classical.contemporary_classical','Contemporary classical',null),
  ('classical.minimalism','Minimalism',null), ('classical.opera','Opera',null), ('classical.orchestral','Orchestral',null),
  ('classical.contemporary_classical.post_minimalism','Post-minimalism',null),
  -- experimental
  ('experimental.avant_garde','Avant-garde',null), ('experimental.noise','Noise',null), ('experimental.drone','Drone',null),
  ('experimental.dark_ambient','Dark ambient',null), ('experimental.field_recordings','Field recordings',null),
  ('experimental.noise.harsh_noise','Harsh noise',null), ('experimental.noise.power_electronics','Power electronics',null)
)
insert into public.genres (slug, name, path, mb_tag)
select replace(regexp_replace(path, '^.*\.', ''), '_', '-'), name, path, coalesce(mb_tag, lower(name))
from t
on conflict do nothing;

update public.genres g set parent_id = p.id
from public.genres p
where g.depth > 1
  and p.path = regexp_replace(g.path, '\.[^.]+$', '')
  and g.parent_id is distinct from p.id;

-- second parents
insert into public.genre_extra_parents (genre_id, parent_id)
select c.id, p.id from (values
  ('gothic-rock','post-punk'), ('dream-pop','pop'), ('dark-ambient','ambient'), ('drone','ambient'),
  ('ska-punk','ska'), ('deathcore','death-metal')
) v(child, parent)
join public.genres c on c.slug = v.child
join public.genres p on p.slug = v.parent
on conflict do nothing;

-- aliases: canonical name, slug, MusicBrainz tag
insert into public.genre_aliases (alias_norm, genre_id, origin)
select distinct on (n) n, id, origin from (
  select public.norm_tag(name) n, id, 'canonical' origin, 1 prio from public.genres
  union all select public.norm_tag(replace(slug, '-', ' ')), id, 'canonical', 2 from public.genres
  union all select public.norm_tag(mb_tag), id, 'mb_genre', 3 from public.genres where mb_tag is not null
) x where n <> '' order by n, prio, id
on conflict (alias_norm) do nothing;

-- extra spellings from Last.fm / Discogs / MusicBrainz
insert into public.genre_aliases (alias_norm, genre_id, origin)
select public.norm_tag(v.alias), g.id, v.origin
from (values
  ('hiphop','hip-hop','lastfm'), ('rap','hip-hop','lastfm'), ('punk','punk-rock','lastfm'),
  ('prog rock','progressive-rock','discogs_style'), ('prog','progressive-rock','lastfm'),
  ('prog metal','progressive-metal','lastfm'), ('postrock','post-rock','lastfm'), ('postpunk','post-punk','lastfm'),
  ('numetal','nu-metal','lastfm'), ('dnb','drum-and-bass','lastfm'), ('d&b','drum-and-bass','lastfm'),
  ('drumnbass','drum-and-bass','lastfm'), ('drum n bass','drum-and-bass','discogs_style'),
  ('synthpop','synth-pop','lastfm'), ('r&b','rnb','mb_genre'), ('rnb','rnb','lastfm'),
  ('rhythm and blues','rnb','lastfm'), ('rhythm & blues','rnb','discogs_style'),
  ('avantgarde','avant-garde','lastfm'), ('electronica','electronic','lastfm'),
  ('goth rock','gothic-rock','discogs_style'), ('goth','gothic-rock','lastfm'), ('brit pop','britpop','discogs_style'),
  ('shoegazing','shoegaze','lastfm'), ('thrash','thrash-metal','discogs_style'), ('melodeath','melodic-death-metal','lastfm'),
  ('doom','doom-metal','lastfm'), ('sludge','sludge-metal','lastfm'), ('stoner','stoner-rock','lastfm'),
  ('psychedelic','psychedelic-rock','lastfm'), ('psych','psychedelic-rock','lastfm'), ('psy trance','psytrance','discogs_style'),
  ('psy-trance','psytrance','discogs_style'), ('triphop','trip-hop','lastfm'), ('lofi hip hop','lo-fi-hip-hop','lastfm'),
  ('intelligent dance music','idm','lastfm'), ('retrowave','synthwave','lastfm'), ('outrun','synthwave','lastfm'),
  ('chill out','chillout','lastfm'), ('bop','bebop','discogs_style'), ('kpop','k-pop','lastfm'), ('jpop','j-pop','lastfm'),
  ('two tone','two-tone','lastfm'), ('modern classical','contemporary-classical','discogs_style'),
  ('folk','folk-acoustic','lastfm'), ('celtic','celtic-folk','lastfm'), ('alternative','alternative-rock','lastfm'),
  ('indie','indie-rock','lastfm'), ('classic rock','rock','lastfm'), ('glam','glam-rock','discogs_style'),
  ('gangsta','gangsta-rap','discogs_style'), ('conscious','conscious-hip-hop','discogs_style'),
  ('new wave of british heavy metal','nwobhm','mb_genre'), ('electronic body music','ebm','mb_genre'),
  ('alt country','alt-country','lastfm'), ('neo soul','neo-soul','lastfm'), ('singer songwriter','singer-songwriter','lastfm')
) v(alias, slug, origin)
join public.genres g on g.slug = v.slug
on conflict (alias_norm) do nothing;
