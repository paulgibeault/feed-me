#!/usr/bin/env python3
"""The made-up content for the App Store screenshots (scripts/store-shots.sh), and the steps that show it.

Writes into OUT_DIR, served at BASE_URL (plain http on 127.0.0.1, which the app allows for the local network):
  feeds/*.xml      RSS for five made-up publications and two made-up podcasts, dated relative to now
  img/, icons/, art/  pictures, site icons and podcast artwork drawn by store-art.swift (shapes, no photos)
  audio/*.m4a      the episodes, spoken by macOS `say` from the text below
  shots.json       the steps FeedMe/StoreShots.swift runs in a Debug build (-FeedMeStoreShots BASE_URL)

Every name, sentence and picture here is ours, made up for the screenshots (App Store guideline 5.2: no publishers'
names, logos or pictures). The publications' web addresses use the reserved .example domain, so they belong to no one;
only the icon, picture, feed and audio addresses are real, on the local server.
Usage: store-demo.py OUT_DIR BASE_URL
       store-demo.py --names   (every made-up name and title, one a line: check-release.sh looks for them)
"""
import email.utils, hashlib, html, json, os, subprocess, sys, time

OUT, BASE = (sys.argv[1], sys.argv[2].rstrip('/') + '/') if len(sys.argv) > 2 else ('', '')
HERE = os.path.dirname(os.path.abspath(__file__))
# "now" for the dates is 9:41 this morning, the time in the screenshots' status bar (or the real time, if earlier)
_t = time.localtime()
NOW = min(time.time(), time.mktime((_t.tm_year, _t.tm_mon, _t.tm_mday, 9, 41, 0, 0, 0, -1)))

# --- the publications: (key, title, host, icon glyph, icon colours) ---
PUBS = {
    'tidepool': ('Tidepool Almanac', 'tidepoolalmanac.example', 'wave', '#2a8c8f', '#1f6f7a'),
    'circuits': ('Small Circuits', 'smallcircuits.example', 'circuit', '#4b3f8f', '#332a6b'),
    'kitchen': ('The Quiet Kitchen', 'quietkitchen.example', 'bowl', '#d0703a', '#b2552a'),
    'nightsky': ('Night Sky Notes', 'nightskynotes.example', 'moon', '#22305e', '#141d3d'),
    'harbor': ('Harborlight Dispatch', 'harborlight.example', 'light', '#c2453a', '#9e3129'),
    'orbit': ('Slow Orbit', 'sloworbit.example', 'orbit', '#1c2c5c', '#0f1a3a'),
    'kettle': ('Kettle & Compass', 'kettleandcompass.example', 'compass', '#e08a2e', '#c0641c'),
}

def paras(*ps): return '\n'.join(f'<p>{html.escape(p)}</p>' for p in ps)


def notes_html(t): return '\n'.join('<p>' + '<br>'.join(html.escape(l) for l in p.split('\n')) + '</p>' for p in t.split('\n\n'))

# --- the articles: (publication, hours ago, title, picture, paragraphs) ---
ARTICLES = [
    ('tidepool', 1.2, 'What the low tide leaves behind', 'shore', [
        'Twice a day the sea steps back from the rocks and leaves a row of small, bright rooms behind it. Walk out at '
        'the bottom of a spring tide and you can look into dozens of them before the water returns.',
        'Each pool is its own weather system. On a sunny afternoon the shallow ones warm up by several degrees and lose '
        'oxygen as they do; the deep ones, shaded by an overhang, stay cool and crowded. Anemones close into soft green '
        'buttons, periwinkles tuck into cracks, and the hermit crabs carry on as if nothing has changed.',
        'The best way to see any of it is to sit still. Give a pool two quiet minutes and the life in it forgets you are '
        'there: a shrimp drifts out from under a frond of weed, a blenny settles on a ledge, a starfish you took for a '
        'stone begins, very slowly, to move.',
        'A few habits keep the pools as you found them. Step on bare rock rather than on weed. Turn a stone over only if '
        'you are going to turn it back, gently, the same way up. Leave shells where they lie, because something may be '
        'living in them. And keep one eye on the water: the tide comes back faster than it seems to go out.',
        'Next week: the seaweeds, and why some of them are better thought of as forests.',
    ]),
    ('nightsky', 2.5, 'Where to look for the planets this week', 'nightsky', [
        'Three planets share the evening sky this week, and you need nothing more than a clear horizon to find them.',
        'Start low in the west about forty minutes after sunset. The brightest point there, steady rather than twinkling, '
        'is the evening star, and it sets within two hours, so look early. Higher and to the south, a fainter golden '
        'point keeps a slow pace against the stars from night to night. Later, rising in the east, comes the giant of '
        'the group; a pair of ordinary binoculars braced against a wall will show up to four of its moons as a neat row '
        'of tiny lights.',
        'If you can, find a spot away from streetlights and give your eyes fifteen minutes to adjust. Red light from a '
        'torch with a sheet of red paper over it will not undo that; a phone screen at full brightness will.',
        'We will be back on Friday with the best nights for the meteor shower, and a simple way to count them.',
    ]),
    ('circuits', 3.4, 'Fixing a forty-year-old radio with a screwdriver and patience', 'radio', [
        'The radio came from a garage sale for the price of a coffee. It hummed, it crackled, and on a good day it found '
        'one station. A weekend later it plays as clearly as it must have done when it was new.',
        'Most of the work was cleaning. Volume and tuning controls collect decades of dust, and a little contact cleaner '
        'worked into each one cured the crackle. The hum came from two tired capacitors in the power supply, a cheap '
        'part that dries out with age. Replacing them took twenty minutes with a soldering iron.',
        'The dial cord, a length of string that turns the tuning needle, had slipped off its pulleys. Re-threading it is '
        'fiddly but forgiving; a photograph taken before you start is the best tool you have.',
        'Old electronics are often easier to repair than new ones: big parts, printed values and plenty of room for your '
        'fingers. Unplug it, take pictures as you go, and leave anything marked high voltage to someone who has done it '
        'before.',
    ]),
    ('harbor', 4.6, 'The town that turned a car park into an orchard', 'orchard', [
        'For years the lot behind the old cinema held forty cars on a busy Saturday and none at all on most weekdays. '
        'This spring the town council tried something different: it kept the painted lines and planted fruit trees '
        'between them.',
        'Volunteers built raised beds from reclaimed timber and filled them with soil donated by a local farm. There '
        'are apples, pears, plums and a single fig, chosen because one of the volunteers could not be talked out of it. '
        'The first blossom arrived in April, and so did the bees.',
        'The trees will not crop properly for another two or three years, but the space is already busy. A school class '
        'visits every Thursday, the library holds a reading hour on the benches, and the council says the bus stop next '
        'door is now the most popular in town.',
        'Anyone can pick a fruit when the time comes. The only rule, according to the sign at the gate, is to leave the '
        'tree in better shape than you found it.',
    ]),
    ('kitchen', 5.5, 'One pot, four seasons: a soup that follows the market', 'soup', [
        'Some recipes are really a method in disguise. This soup is one of them: the same five steps all year round, '
        'with whatever the market has most of this week.',
        'Soften an onion in a little oil with a pinch of salt. Add something sturdy, such as carrots, squash or potatoes, '
        'cut small, and let it colour. Pour in water or stock to cover by a finger, simmer until everything is tender, '
        'then add something green for the last few minutes: peas, spinach, beans or herbs.',
        'Finish with acid and fat. A squeeze of lemon, a spoon of yoghurt or a swirl of good oil changes a pleasant soup '
        'into one people ask about. Taste, add salt, taste again.',
        'In winter, add a handful of lentils with the water. In summer, serve it barely warm with torn bread. In every '
        'season, make double: it is better the next day.',
    ]),
    ('tidepool', 20.0, 'A field guide to the clouds over your commute', 'clouds', [
        'Clouds are the weather forecast written across the sky, and you can learn to read the basics on the way to '
        'work.',
        'High, thin streaks that look like brushed hair form miles above you, where the air is cold enough for ice. On '
        'their own they mean fair weather; when they thicken into a milky sheet over a day, rain is often on its way. '
        'Puffy heaps with flat bottoms are fair-weather clouds, built by warm air rising from the ground. If they keep '
        'growing taller through the afternoon, take an umbrella.',
        'Low, grey, featureless cloud that hides the tops of buildings is drizzle cloud. It rarely means a downpour, but '
        'it seldom clears quickly either.',
        'Try naming one cloud every morning for a week. By Friday you will be making your own forecasts, and some of them '
        'will be right.',
    ]),
    ('harbor', 8.0, 'Library reading rooms stay open later this winter', None, [
        'The central library will keep its reading rooms open until nine on weekday evenings from next month, after a '
        'busy autumn in which every seat was often taken by mid-afternoon.',
        'Staff say the late hours are aimed at students and at people who work during the day. The quiet room on the '
        'second floor will have more desk lamps and power points, and the café on the ground floor will stay open until '
        'seven. The children\'s library keeps its usual hours, with a story time added on Saturday mornings.',
        'The change is funded for one winter as a trial. The library is asking visitors to fill in a short card at the '
        'front desk saying when they came and what they used, so that it can decide whether to keep the longer hours '
        'next year.',
    ]),
    ('circuits', 27.0, 'Why your phone feels warm while it charges', 'circuit', [
        'A phone that warms up on the charger is doing exactly what it was designed to do. Moving energy into a battery '
        'is never perfectly efficient, and the small amount that is lost turns into heat.',
        'Most of that warmth comes in the first part of a charge, when the phone accepts power quickly. As the battery '
        'fills, the charging circuit slows down to protect it, and the phone cools. Many phones also learn your routine '
        'and hold the last few percent until shortly before you usually unplug.',
        'Heat is what wears batteries out over the years, so a few habits help. Take a thick case off if the phone gets '
        'properly hot, keep it out of direct sun, and avoid playing demanding games while it charges. Warm is normal; too '
        'hot to hold comfortably is worth a look.',
    ]),
]

# --- the podcasts: (show, hours ago, title, notes, spoken script, voice) ---
EPISODES = [
    ('orbit', 6.0, 'The comet that keeps coming back',
     'Some comets visit once and leave for good. Others return on a schedule you could set a calendar by. This week: how '
     'astronomers predicted a return decades ahead, and what a comet is actually made of.\n\n'
     '0:00 Welcome\n0:20 Dark lumps of ice\n0:50 Predicting a return\n1:30 Where comets come from\n2:10 Meteor showers\n\n'
     'Slow Orbit is made by two people and a very old telescope. Clear skies!',
     'Hello, and welcome to Slow Orbit, the unhurried podcast about the sky. This week, a comet that keeps coming back. '
     'Most comets spend nearly all of their lives far out in the cold, beyond the planets, where they are simply dark '
     'lumps of ice and dust. Only when one falls inward towards the Sun does it warm up, release gas, and grow the long, '
     'glowing tail that we see from Earth. Some of them make that journey only once. Others are caught in long, '
     'stretched orbits, and they return again and again, every few years or every few centuries. Astronomers worked '
     'out long ago that if you measure a comet carefully on one visit, you can predict the next. That was one of the '
     'great early tests of the idea that the same simple laws govern everything in the sky, from a falling apple to a '
     'wandering comet. Today we know a great deal more. Spacecraft have flown past comets, photographed their surfaces, '
     'and even landed on one. They found something like a dirty snowball, or perhaps an icy dirtball: dark dust mixed '
     'with frozen water and gas, cratered, cracked and surprisingly fragile. Every time a comet passes the Sun it loses '
     'a little of itself, and the dust it leaves behind spreads out along its path. '
     'Where do they come from? The short-period comets, the ones that return within a human lifetime, seem to start out '
     'in a broad belt of icy bodies just beyond the outermost planet. The long-period ones fall in from much further '
     'away, from a vast, faint cloud that may surround the whole solar system, so far out that the Sun is just a bright '
     'star. A passing star, or the slow pull of the galaxy itself, can nudge one of those distant bodies inward, and '
     'thousands of years later it arrives in our sky. Once it is here, the planets have their say. A close pass by a '
     'giant planet can shorten a comet\'s orbit, so that it comes back every few years, or fling it out of the solar '
     'system for good. That is why astronomers keep measuring each returning comet: every visit is a little different, '
     'and every visit teaches them a little more about the forces that shaped our neighbourhood. You do not need a '
     'telescope to take part. When a comet is bright enough to see, a pair of binoculars and a dark sky are plenty, and '
     'a sketch of what you see, with the date and time, is exactly the kind of record astronomers have kept for '
     'centuries. When the Earth crosses a comet\'s trail, '
     'once a year, we see a meteor shower. So the next time you see a shooting star, you might be watching a tiny piece '
     'of a comet that passed by long before you were born. That is all for this week. Look up when you can, and we will '
     'see you next time on Slow Orbit.', 'Samantha'),
    ('kettle', 7.5, 'Night trains and the art of arriving',
     'Falling asleep in one city and waking up in another is one of travel\'s small miracles. We talk about sleeper '
     'trains, what to pack for a night on the rails, and why the slow way is often the best way.\n\n'
     '0:00 Hello from the platform\n0:25 Going to sleep in one city\n1:05 What to pack\n1:50 Arriving rested\n\n'
     'Next time: the art of the long lunch. Send us your favourite slow journeys.',
     'This is Kettle and Compass, a travel show for people who like to take their time. Today, night trains. There is '
     'something about going to sleep in one place and waking up in another that no aeroplane can match. You board in '
     'the evening, find your cabin, and watch the city lights thin out into fields and villages. Somewhere in the night '
     'the train slows for a station you will never see, and then gathers speed again. In the morning you raise the '
     'blind and the light is different, the hills are different, and someone is bringing coffee down the corridor. A '
     'few tips if you are trying it for the first time. Pack a small bag for the night, separate from your main luggage, '
     'with everything you need until morning. Bring a water bottle and a layer, because cabins are often warmer or '
     'cooler than you expect. Earplugs and an eye mask take up almost no room and make a great deal of difference. If '
     'you can, book a cabin to yourself the first time; sharing is cheaper and often friendly, but a first night on '
     'the rails is easier with a door you can close. Eat before you board, or bring a simple supper, because the '
     'dining car, where there is one, tends to close early. And talk to the attendant. They have made this journey '
     'hundreds of times, and they know which side of the train has the view at sunrise. '
     'Then there is the arrival itself. A flight drops you at an airport an hour from anywhere, tired and blinking. A '
     'night train usually brings you into the middle of the city, at the old station, often just as the cafés are '
     'opening. You step down with your bag, buy a coffee, and the day is already yours. '
     'Leave time at the other end, though: arriving rested is the whole point. Next week, we will '
     'look at the art of the long lunch. Until then, travel slowly.', 'Daniel'),
    ('orbit', 80.0, 'Listening to glaciers',
     'Ice is noisy. Microphones lowered into meltwater pick up pops, creaks and fizzing as air bubbles trapped for '
     'centuries escape. What researchers learn by listening.',
     'Welcome back to Slow Orbit. This week we come down to Earth to listen to glaciers. Ice is surprisingly noisy. '
     'Lower a microphone into the water at the edge of a glacier and you hear popping, crackling and fizzing, as tiny '
     'bubbles of air, trapped when the snow first fell, burst free. Researchers use those sounds to learn how quickly '
     'the ice is melting. See you next time.', 'Samantha'),
    ('kettle', 150.0, 'The perfect picnic, anywhere',
     'A good picnic needs less than you think. Our short guide to eating outdoors, from city parks to mountain paths.',
     'This is Kettle and Compass. A good picnic needs less than you think: something to sit on, something to share, and '
     'a view. Bring bread, something salty, something sweet, and fruit that travels well. Take everything home with you. '
     'Until next time, travel slowly.', 'Daniel'),
]

# the first-launch topics: the real picker's topics and which start ticked (#starter-feeds in index.html), with the
# made-up publications in them; only the feeds that get followed need to exist
TOPICS = [
    ('News', True, ['harbor']),
    ('Technology', True, ['circuits']),
    ('Science', True, ['tidepool', 'nightsky']),
    ('Podcasts', True, ['orbit', 'kettle']),
    ('Videos', True, [('Workbench Weekly', 'workbenchweekly.example')]),
    ('Design & Culture', False, ['kitchen', ('Grid & Grain', 'gridandgrain.example'), ('Paper Lantern Review', 'paperlantern.example')]),
    ('Sports', False, [('Sideline Sketchbook', 'sidelinesketchbook.example'), ('The Long Pass', 'thelongpass.example')]),
]


def rfc822(hours_ago): return email.utils.formatdate(NOW - hours_ago * 3600, usegmt=True)


def slug(s): return ''.join(ch if ch.isalnum() else '-' for ch in s.lower()).strip('-')


def write(path, data, mode='w'):
    path = os.path.join(OUT, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, mode) as f: f.write(data)


def feed_url(key): return BASE + f'feeds/{key}.xml'


def art():
    spec = []
    for key, (title, host, glyph, bg, bg2) in PUBS.items():
        spec.append({'file': f'icons/{key}.png', 'kind': 'icon', 'w': 180, 'h': 180, 'glyph': glyph, 'bg': bg, 'bg2': bg2})
    spec.append({'file': 'art/orbit.jpg', 'kind': 'cover', 'w': 1000, 'h': 1000, 'glyph': 'orbit', 'title': 'Slow Orbit',
                 'sub': 'A PODCAST ABOUT THE SKY', 'bg': '#22356b', 'bg2': '#0c1530'})
    spec.append({'file': 'art/kettle.jpg', 'kind': 'cover', 'w': 1000, 'h': 1000, 'glyph': 'compass', 'title': 'Kettle & Compass',
                 'sub': 'TRAVEL, SLOWLY', 'bg': '#ec9a3c', 'bg2': '#b9521a'})
    for pic in sorted({a[3] for a in ARTICLES if a[3]}):
        spec.append({'file': f'img/{pic}.jpg', 'kind': pic, 'w': 1200, 'h': 675})
    j = json.dumps(spec, sort_keys=True)
    stamp = hashlib.sha1((j + open(os.path.join(HERE, 'store-art.swift')).read()).encode()).hexdigest()
    if os.path.exists(os.path.join(OUT, 'art.stamp')) and open(os.path.join(OUT, 'art.stamp')).read() == stamp: return
    write('art.json', j)
    subprocess.run(['swift', os.path.join(HERE, 'store-art.swift'), 'art', os.path.join(OUT, 'art.json'), OUT], check=True)
    write('art.stamp', stamp)


def audio():
    out = {}
    for show, _, title, _, script, voice in EPISODES:
        name = f'audio/{show}-{slug(title)}.m4a'
        path = os.path.join(OUT, name)
        stamp = path + '.' + hashlib.sha1((voice + script).encode()).hexdigest()[:10]
        if not os.path.exists(stamp):
            os.makedirs(os.path.dirname(path), exist_ok=True)
            v = subprocess.run(['say', '-v', '?'], capture_output=True, text=True).stdout
            args = ['-v', voice] if any(l.startswith(voice + ' ') for l in v.splitlines()) else []
            subprocess.run(['say', *args, '-r', '165', '--file-format=m4af', '--data-format=aac', '-o', path, script], check=True)
            open(stamp, 'w').close()
        info = subprocess.run(['afinfo', path], capture_output=True, text=True).stdout
        dur = next((float(l.split()[-2]) for l in info.splitlines() if 'estimated duration' in l), 120.0)
        out[(show, title)] = (name, os.path.getsize(path), int(round(dur)))
    return out


def feeds(audio_files):
    by = {}
    for key, hours, title, pic, ps in ARTICLES:
        host = PUBS[key][1]
        img = f'<media:content url="{BASE}img/{pic}.jpg" medium="image" type="image/jpeg" width="1200" height="675"/>' if pic else ''
        by.setdefault(key, []).append(
            f'<item><title>{html.escape(title)}</title><link>https://{host}/{slug(title)}</link>'
            f'<guid isPermaLink="false">{key}-{slug(title)}</guid><pubDate>{rfc822(hours)}</pubDate>'
            f'<description>{html.escape(ps[0])}</description><content:encoded>{html.escape(paras(*ps))}</content:encoded>{img}</item>')
    for show, hours, title, notes, _, _ in EPISODES:
        name, size, dur = audio_files[(show, title)]
        host = PUBS[show][1]
        by.setdefault(show, []).append(
            f'<item><title>{html.escape(title)}</title><link>https://{host}/episodes/{slug(title)}</link>'
            f'<guid isPermaLink="false">{show}-{slug(title)}</guid><pubDate>{rfc822(hours)}</pubDate>'
            f'<description>{html.escape(notes_html(notes))}</description>'
            f'<enclosure url="{BASE}{name}" length="{size}" type="audio/mp4"/>'
            f'<itunes:duration>{dur}</itunes:duration></item>')
    for key, items in by.items():
        title, host = PUBS[key][0], PUBS[key][1]
        image = f'<itunes:image href="{BASE}art/{key}.jpg"/>' if key in ('orbit', 'kettle') else ''
        write(f'feeds/{key}.xml',
              '<?xml version="1.0" encoding="UTF-8"?>\n<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" '
              'xmlns:media="http://search.yahoo.com/mrss/" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>'
              f'<title>{html.escape(title)}</title><link>https://{host}/</link><description>{html.escape(title)}</description>'
              f'{image}{"".join(items)}</channel></rss>\n')


def topics_json():
    out = []
    for topic, on, keys in TOPICS:
        fs = []
        for k in keys:
            if isinstance(k, tuple): fs.append({'title': k[0], 'url': f'https://{k[1]}/feed.xml', 'siteUrl': f'https://{k[1]}'})
            else: fs.append({'title': PUBS[k][0], 'url': feed_url(k), 'siteUrl': f'https://{PUBS[k][1]}', **({'podcast': True} if k in ('orbit', 'kettle') else {})})
        out.append({'topic': topic, 'on': on, 'feeds': fs})
    return out


def shots():
    """The steps, in the order they run; `file` names the screenshot taken after a step (its store order)."""
    icons = {PUBS[k][1]: BASE + f'icons/{k}.png' for k in PUBS}
    lead, episode, dark_ep = ARTICLES[0][2], EPISODES[0][2], EPISODES[1][2]
    wait_until = lambda cond, secs: f"for (let i = 0; i < {secs * 4} && !({cond}); i++) await new Promise(r => setTimeout(r, 250));"
    by_title = lambda t: f"[...S.articles.values()].find(a => a.title === {json.dumps(t)})"
    return [
        # the made-up topics in the first-launch picker, and the publications' icons saved the way findIcon saves them
        {'wait': 2, 'js': f"""
            $('#starter-feeds').textContent = {json.dumps(json.dumps(topics_json()))};
            for (const [h, u] of Object.entries({json.dumps(icons)})) iconCache()[h] = {{ u: await window.native.call('icon.save', {{ url: u, fresh: true }}), at: Date.now() }};
            lsSet('feedme.icons', iconMap);
            welcomeOpen(TOPICS(), {{ topics: true }});
            return 'topics ' + $$('#w-list .wgrp').length;"""},
        {'file': '05-topics', 'wait': 0.5, 'js': "$('#w-list').scrollTop = 0; return 1;"},
        # Follow: the feeds load from the local server
        {'file': '01-cards', 'wait': 4, 'js': f"""
            // as a person might: The Quiet Kitchen too, from the topic that starts unticked
            const k = $$('#w-list input[data-u]').find(i => i.dataset.u === {json.dumps(feed_url('kitchen'))});
            k.checked = true; k.dispatchEvent(new Event('change', {{ bubbles: true }}));
            // and leaves out the video channel (the demo has no videos to show; its feed doesn't exist)
            const v = $$('#w-list input[data-u]').find(i => i.dataset.u.includes('workbenchweekly'));
            v.checked = false; v.dispatchEvent(new Event('change', {{ bubbles: true }}));
            $('#w-go').click();
            await new Promise(r => setTimeout(r, 500));
            {wait_until('!S.refreshing && S.feeds.every(f => f.lastFetched)', 40)}
            const bad = S.feeds.filter(f => f.error || !f.lastFetched);
            if (bad.length) throw new Error('feeds not loaded: ' + bad.map(f => f.title + ' (' + (f.error || 'not fetched') + ')').join(', '));
            setView({{ type: 'all' }}); render(); $('#list').scrollTop = 0;
            return S.feeds.map(f => f.title).join(', ');"""},
        {'file': '02-article', 'wait': 3, 'js': f"selectArticle({by_title(lead)}.id); return 1;"},
        # the newest Slow Orbit episode, playing, a third of the way in, in the full player
        {'file': '03-player', 'wait': 4, 'js': f"""
            goBack(); await new Promise(r => setTimeout(r, 600));
            const a = {by_title(episode)}; selectArticle(a.id); await new Promise(r => setTimeout(r, 600));
            playEpisode(a.id); {wait_until('P.el.duration > 0 && !P.el.paused', 20)}
            P.el.currentTime = P.el.duration * 0.34;
            await new Promise(r => setTimeout(r, 5000)); // the system's Now Playing settles (the simulator shows it in the Dynamic Island at first)
            npShow(); return P.el.duration;"""},
        # the widgets, with what the page and the player shared with them
        {'wait': 3, 'js': "npHide(() => goBack()); return 1;"},
        {'file': '04-widgets', 'native': 'widgets', 'wait': 6},
        {'native': 'close-widgets', 'wait': 1, 'js': "if (playing()) P.el.pause(); return 1;"},
        # dark: the episode page of the other podcast, then the settings with the themes
        {'wait': 1, 'js': "$('#btn-settings').click(); await new Promise(r => setTimeout(r, 400)); $(\".seg[data-set=theme] button[data-v=dark]\").click(); $('#dlg-settings').close(); return S.settings.theme;"},
        {'file': '06-episode-dark', 'wait': 3, 'js': f"const a = {by_title(dark_ep)}; selectArticle(a.id); return 1;"},
        {'file': '07-settings-dark', 'wait': 2, 'js': """
            goBack(); await new Promise(r => setTimeout(r, 600));
            $('#btn-settings').click(); return 1;"""},
    ]


if sys.argv[1:] == ['--names']:
    names = {p[0] for p in PUBS.values()} | {p[1] for p in PUBS.values()} | {a[2] for a in ARTICLES} | {e[2] for e in EPISODES}
    print('\n'.join(sorted(names | {f[0] for t in TOPICS for f in t[2] if isinstance(f, tuple)})))
    sys.exit()
os.makedirs(OUT, exist_ok=True)
art()
feeds(audio())
write('shots.json', json.dumps(shots(), indent=1))
print(f'demo content: {OUT}')
