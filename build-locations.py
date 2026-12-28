#!/usr/bin/env python3
"""Generate the Central Virginia location pages for Always Precise Investigations.

Each page targets "private investigator <place>" plus the infidelity/adultery
cluster for that locality. Content is unique per page (locality facts, nearby
areas, court venue, tailored FAQ) — near-duplicate templates get filtered by
Google rather than ranked.

Run from the repo root:  python3 build-locations.py
"""
import os, html, json

DOMAIN = "https://alwayspreciseinvestigations.net"
PHONE_DISPLAY = "(434) 907-0975"
PHONE_LINK = "+14349070975"
EMAIL = "AlwaysPreciseInvestigations@gmail.com"
LICENSE = "Va DCJS #11-9159"

# NAP exactly as it appears on the Google Business Profile — name, address and
# phone must match the listing character for character, since inconsistent
# citations are what hold a business out of the local pack. GBP_URL is the
# listing's stable cid link, which ties this site to that listing.
ADDRESS = {"@type": "PostalAddress", "streetAddress": "503 Old Plantation Dr #303",
           "addressLocality": "Lynchburg", "addressRegion": "VA",
           "postalCode": "24502", "addressCountry": "US"}
GEO = {"@type": "GeoCoordinates", "latitude": 37.309454, "longitude": -79.2683106}
HOURS = [{"@type": "OpeningHoursSpecification",
          "dayOfWeek": ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
          "opens": "07:00", "closes": "22:00"}]
GBP_URL = "https://maps.google.com/?cid=1285488950812777376"

# THE DATE THE GENERATED CONTENT WAS LAST DELIBERATELY REVISED. `lastmod` is the
# one sitemap hint Google has said it actually uses (priority and changefreq it
# ignores), so it is worth carrying — but only while it stays true, which is why
# this is a constant somebody edits rather than a build date or a git date.
#
# A BUILD DATE WOULD LIE every time CI regenerates an unchanged page. A GIT DATE
# IS WORSE THAN THAT: `test-deploy.mjs` asserts the committed sitemap is
# byte-for-byte what the generator produces, and a date read from `git log` moves
# the moment this file is committed — so the sitemap generated before the commit
# would stop matching the one generated after it, and the deploy guard would
# fail on the NEXT day rather than this one. Bump this by hand when the location
# content actually changes.
CONTENT_REVISED = "2026-11-07"
FACEBOOK = "https://www.facebook.com/AlwaysPreciseInvestigations/"

# THE GEOGRAPHY HIERARCHY HAS ONE WRITER (owner, 2026-09-13, finalization).
#
#   PRIMARY UMBRELLA      Central Virginia
#   CORE LOCAL REGION     Greater Lynchburg Region
#   CORE COMMUNITIES      Lynchburg, Forest, Rustburg, Bedford, Amherst,
#                         Appomattox, Altavista, Smith Mountain Lake / Moneta
#   EXTENDED              Roanoke, Farmville, Danville, Charlottesville and
#                         other reasonable Central Virginia markets — kept for
#                         coverage, NEVER described as Greater Lynchburg.
#
# Two rules ride on top of it. The brand line is no longer "all of Virginia".
# And PROCESS SERVICE IS SCOPED MORE TIGHTLY THAN EVERY OTHER SERVICE: the
# investigation, insurance and legal work legitimately travels farther, so this
# file must not flatten them all to one radius — "do not imply every service has
# identical geographic limits" is the owner's own line.
#
# `test-deploy.mjs` holds three guards over this: no page may offer process
# service beside a statewide phrase, any page offering it must state the radius,
# and the retired brand line may not return.
BRAND_LINE = "Serving Greater Lynchburg and Central Virginia since 2014"

PROCESS_AREA = ("Process service is available throughout Greater Lynchburg and nearby Central "
                "Virginia communities, with additional locations considered based on distance and "
                "availability.")
# The card carries the SAME sentence rather than a shortened twin. A second
# phrasing of one coverage claim is a second thing to drift, and this claim has
# now been corrected three times.
PROCESS_CARD = PROCESS_AREA
# The localities where process service is a normal market. Schema and visible
# copy both read this list, so a city cannot appear as a process market in
# structured data while the page says otherwise (owner, 2026-09-13 §8).
PROCESS_MARKETS = ["Lynchburg", "Forest", "Rustburg", "Bedford", "Amherst", "Appomattox",
                   "Altavista", "Moneta", "Smith Mountain Lake", "Roanoke", "Farmville"]
# AND A LOCALITY OUTSIDE THAT LIST SAYS SO (owner, 2026-09-13, final clarity
# change). Silence was the earlier answer and it left the visitor to guess. This
# is the whole statement those pages may make about process service: it states
# the exclusion, it keeps the rest of the page's services open, and it carries
# no "considered based on distance and availability" clause, because the owner's
# brief forbids implying process service can be requested case by case there.
PROCESS_EXCLUDED = ("Process service is not currently offered in this market. Other investigative "
                    "services may still be available.")
SERVICE_AREA_PARA = ("Always Precise Investigations serves Lynchburg and surrounding Central "
                     "Virginia communities, including Forest, Rustburg, Bedford, Amherst, "
                     "Appomattox, Altavista, and the Smith Mountain Lake area. " + PROCESS_AREA)


# Each locality carries VERIFIABLE FACTS ONLY — which localities are covered from
# it and the roads it is reached on. That is the whole list, and it is deliberate.
#
# THE 2026-09-12 VERSION OF THIS FILE WENT FURTHER AND WAS WRONG TO. It carried a
# `ground` field describing what working each place "actually involves" — Bedford
# roads carrying "a few dozen vehicles an hour", Farmville noticing a strange
# vehicle "within a day or so", Roanoke holding "the heaviest concentration of
# claim activity", Charlottesville supporting "a dense legal sector". None of that
# was measured and none of it was the owner's. It was written to make six pages
# read differently from each other, which is the exact motive the owner ruled out
# on 2026-09-13: do not invent hyper-local stories, neighborhood details,
# courthouse familiarity, case examples, client outcomes or "we frequently work
# in..." claims to make city pages unique.
#
# The court name went with it. Naming a circuit court is a public fact, but the
# sentence it sat in — "cases here are typically filed through X, and every report
# we produce is written to be usable there" — is a familiarity claim about us, and
# it was on all six pages. There is no `court` field now, so it cannot come back
# by being filled in.
#
# ACCURACY COSTS UNIQUENESS HERE AND THAT IS THE RIGHT TRADE. Unique main content
# drops from ~44% to what plain geography can honestly carry. The way to raise it
# again is the owner's own answers about their own business, not invention.
PLACES = [
    {
        "desc": "Private investigator serving Lynchburg, Forest and nearby Virginia communities. Call (434) 907-0975 for a confidential infidelity or child custody consultation.",
        "slug": "lynchburg-va", "place": "Lynchburg", "kind": "city",
        "county": "Central Virginia",
        "detail": "the Hill City on the James River, bordered by Campbell, "
                  "Bedford and Amherst counties",
        "corridor": "US 29, US 460 and Route 501",
        "covers": "Forest, Rustburg, Madison Heights, Amherst, Appomattox, "
                  "Altavista and the Smith Mountain Lake area",
        "communities": ["Lynchburg", "Forest", "Rustburg", "Madison Heights", "Amherst",
                         "Appomattox", "Altavista", "Moneta", "Smith Mountain Lake", "Evington"],
        "region": "greater_lynchburg",
        # The one locality fact that is unrepeatable and needs no research: the
        # office is here. Verifiable from the address already on every page.
        "note": "Lynchburg is where our office is, so work in the city and the "
                "counties around it starts without travel time.",
        "process": True,
    },
    {
        "slug": "bedford-va", "place": "Bedford", "kind": "town",
        "county": "Bedford County",
        "detail": "the county seat below the Peaks of Otter",
        "corridor": "US 460 and Route 122",
        "covers": "Bedford County and the Smith Mountain Lake / Moneta area",
        "communities": ["Bedford", "Moneta", "Smith Mountain Lake", "Goode"],
        "region": "greater_lynchburg",
        # A civic fact, the shape of Charlottesville's and Roanoke's notes: the
        # independent city became a town of Bedford County on 1 July 2013. Older
        # records and mailing habits still say "Bedford City", which matters to
        # anyone searching records for an address there. Nothing about us.
        "note": "Bedford gave up its status as an independent city and became a "
                "town within Bedford County on July 1, 2013, so older records and "
                "addresses may still describe it as Bedford City.",
        # Bedford is the city page search actually shows (85 impressions in 28
        # days at an average position of 11.4, Search Console via the owner,
        # 2026-12-09), and the generic description named neither Bedford County
        # nor Smith Mountain Lake, both places this page answers for. The TITLE
        # is deliberately untouched: it is what earned the impressions.
        "desc": "Private investigator for Bedford, VA, Bedford County and Smith "
                "Mountain Lake. Confidential cheating spouse, custody and "
                f"surveillance. Call {PHONE_DISPLAY}.",
        "process": True,
    },
    {
        "slug": "roanoke-va", "place": "Roanoke", "kind": "city",
        "county": "Roanoke County",
        "detail": "the Star City of the Roanoke Valley, reached from Lynchburg "
                  "out Route 460",
        "corridor": "I-81, US 220 and US 460",
        "covers": "Roanoke City, Roanoke County, Salem and Vinton",
        "communities": ["Roanoke", "Salem", "Vinton"],
        "region": "central_virginia",
        # Four separate localities sharing one valley and a lot of Roanoke mailing
        # addresses is a civic fact, not a claim about us.
        "note": "Roanoke City, Roanoke County, Salem and Vinton are four separate "
                "localities in one valley, so the address decides which one a "
                "matter belongs to.",
        "process": True,
    },
    {
        "slug": "charlottesville-va", "place": "Charlottesville", "kind": "city",
        "county": "Central Virginia",
        "detail": "the independent city surrounded by Albemarle County",
        "corridor": "US 29 and I-64",
        "covers": "Charlottesville and Albemarle County",
        "communities": ["Charlottesville"],
        "region": "central_virginia",
        "note": "Charlottesville is an independent city completely surrounded by "
                "Albemarle County, so a great many addresses that read as "
                "Charlottesville sit in the county.",
        # OUTSIDE the process radius on the owner's own rule until they say
        # otherwise. The page still offers every other service.
        "process": False,
    },
    {
        "slug": "farmville-va", "place": "Farmville", "kind": "town",
        "county": "Prince Edward County",
        "detail": "the Prince Edward County seat",
        "corridor": "US 460 and US 15",
        "covers": "Prince Edward, Cumberland and Buckingham counties",
        "communities": ["Farmville"],
        "region": "central_virginia",
        "note": "",
        "process": True,
    },
    {
        "slug": "danville-va", "place": "Danville", "kind": "city",
        "county": "Southside Virginia",
        "detail": "the Dan River city on the North Carolina line",
        "corridor": "US 29 and US 58",
        "covers": "Danville and Pittsylvania County",
        "communities": ["Danville"],
        "region": "central_virginia",
        # A licence boundary is a fact about the licence, not a story about a case.
        "note": "Danville sits on the North Carolina line, and a Virginia "
                "investigator's authority stops at that line.",
        "process": False,
    },
]
NEARBY = {
    "lynchburg-va": ["bedford-va", "roanoke-va", "farmville-va", "charlottesville-va"],
    "bedford-va": ["lynchburg-va", "roanoke-va"],
    "roanoke-va": ["bedford-va", "lynchburg-va"],
    "charlottesville-va": ["lynchburg-va", "farmville-va"],
    "farmville-va": ["lynchburg-va", "charlottesville-va", "danville-va"],
    "danville-va": ["lynchburg-va", "farmville-va"],
}
for _p in PLACES:
    _p["nearby"] = NEARBY[_p["slug"]]
BY_SLUG = {p["slug"]: p for p in PLACES}

# THE PUBLIC SITE'S CHROME — header, footer and the phone's two-button bar —
# has ONE writer, and it is this file. The generated pages are composed from it,
# and the hand-written pages (the homepage, the service pages, Legal, Insurance,
# Vendor, Privacy, the 404) carry the same bytes; a deploy test holds every page
# to it, so the navigation cannot say one thing on one page and another on the
# next. `current` marks the page a link points at with aria-current, and only on
# a link whose address IS that page.
#
# THE LOGO IS THE ONE THE LIVE SITE'S HEADER SHOWS — assets/logo-lockup.svg, the
# navy and red scales of justice in a white badge, unchanged since 2026-08-02.
# The owner chose it on 2026-10-10 from a side-by-side of the live header and the
# white diamond. Only its height is set, in site.css; the width and height
# attributes are the file's own 240x68 viewbox proportions.
SITE_CSS = "/assets/site.css?v=2"
NAV = [("/#private", "Private Investigations"),
       ("/child-custody-investigations/", "Child Custody"),
       ("/infidelity-investigations/", "Spouse / Relationship"),
       ("/#how", "How It Works"),
       ("/#other", "Other Services")]
NAV_CTA = ("/#contact", "Contact / Intake")
FOOT_NAV = [("/#private", "Private Investigations"),
            ("/child-custody-investigations/", "Child Custody"),
            ("/infidelity-investigations/", "Spouse / Relationship"),
            ("/insurance-investigations/", "Insurance"),
            ("/legal-investigations/", "Legal"),
            ("/private-investigator/", "Service Areas"),
            ("/#about", "About"),
            ("/#contact", "Contact"),
            ("/privacy", "Privacy Policy")]
ICON_PHONE = ('<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" '
              'stroke-linecap="round" stroke-linejoin="round"><path d="M22 16.9v3a2 2 0 0 1-2.2 2 19.8 19.8 0 0 1-8.6-3.1 '
              '19.5 19.5 0 0 1-6-6A19.8 19.8 0 0 1 2.1 4.2 2 2 0 0 1 4.1 2h3a2 2 0 0 1 2 1.7c.1 1 .4 1.9.7 2.8a2 2 0 0 1-.5 '
              '2.1L8 9.9a16 16 0 0 0 6 6l1.3-1.3a2 2 0 0 1 2.1-.4c.9.3 1.8.6 2.8.7a2 2 0 0 1 1.7 2z"/></svg>')
ICON_PEN = ('<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" '
            'stroke-linecap="round" stroke-linejoin="round"><path d="M12 20h9"/><path d="M16.5 3.5a2.1 2.1 0 0 1 3 3L7 19l-4 1 1-4z"/></svg>')

def _links(items, current, indent):
    return "\n".join(f'{indent}<a href="{h}"' + (' aria-current="page"' if h == current else "") + f'>{t}</a>'
                     for h, t in items)

def site_header(current=""):
    nav = _links(NAV, current, "      ")
    menu = _links(NAV, current, "        ")
    cta_h, cta_t = NAV_CTA
    return f"""<a class="skip" href="#main">Skip to content</a>

<header class="site-head">
  <div class="head-in">
    <a class="brand" href="/" aria-label="Always Precise Investigations home"><img src="/assets/logo-lockup.svg" alt="Always Precise Investigations — scales of justice logo" width="240" height="68"></a>
    <nav class="site-nav" aria-label="Main">
{nav}
      <a class="nav-cta" href="{cta_h}">{cta_t}</a>
    </nav>
    <a class="head-call" href="tel:{PHONE_LINK}">{ICON_PHONE}<span>{PHONE_DISPLAY}</span></a>
    <details class="menu">
      <summary><span class="bars" aria-hidden="true"></span>Menu</summary>
      <nav aria-label="Main">
{menu}
        <a class="nav-cta" href="{cta_h}">{cta_t}</a>
      </nav>
    </details>
  </div>
</header>"""

# A BUSINESS PAGE'S BAR OPENS ITS OWN DOOR. A law firm is never routed through the
# private-client intake and a carrier is never shown the consumer side (both
# standing rules), so Legal passes "legal", Insurance and its Vendor page pass
# "insurance", and only the consumer pages get the private door.
# THE PRIVATE BAR'S "Online Intake" OPENS THE TWO-OPTION CHOOSER (owner,
# 2026-11-07): a quick confidential inquiry, or the detailed intake as before.
DOORS = {"private": ("/get-started/", "Online Intake"),
         "legal": ("/intake/?assignment=legal", "Submit Assignment"),
         "insurance": ("/intake/?assignment=insurance", "Submit Assignment")}

def site_footer(current="", door="private"):
    door_h, door_t = DOORS[door]
    return f"""<footer class="site-foot">
  <div class="wrap">
    <div>
      <div class="fname">Always Precise Investigations, LLC</div>
      <div class="row"><a href="tel:{PHONE_LINK}">{PHONE_DISPLAY}</a></div>
      <div class="row"><a href="mailto:{EMAIL}">{EMAIL.replace("@", "@<wbr>")}</a></div>
      <div class="row lic">{LICENSE} · Licensed and Insured</div>
      <div class="row">{BRAND_LINE}</div>
    </div>
    <nav aria-label="Footer">
{_links(FOOT_NAV, current, "      ")}
    </nav>
    <div class="base">All investigations are conducted strictly within the law.</div>
  </div>
</footer>

<div class="mobile-actions" aria-label="Quick contact">
  <a href="tel:{PHONE_LINK}">{ICON_PHONE}<span class="ma-call">Call Privately<span class="ma-num">{PHONE_DISPLAY}</span></span></a>
  <a class="ma-intake" href="{door_h}">{ICON_PEN}{door_t}</a>
</div>"""

# THE PRINTED NUMBER CAME BACK TO THE HEADER (owner, 2026-11-07, from the
# November audit in docs/SEO-AUDIT-2026-11.md). Until the 2026-10-10 redesign
# every page's header said "Call (434) 907-0975"; the redesign dropped it, and a
# desktop visitor landing on a city or service page then saw no number and no
# button in the first screen. A desktop "tel:" link often dials nothing, so the
# DIGITS are what matter there. It sits OUTSIDE the nav (the nav is the brief's
# six), shows from 721px up, and on a phone the sticky bar carries the digits
# under "Call Privately" instead, because the phone header has no room for them.

# THE LANDING PAGE'S OWN ACTIONS, ONE WRITER (same audit). The hero already
# promised a "free confidential consultation" with nothing to press. Each page
# passes its own door: the city pages and the hub the private door, Infidelity
# and Child Custody the same door with their answer preselected. The hand-written
# pages carry these bytes, and a deploy guard holds every one to its door.
# Since 2026-11-08 every public private-client intake button opens the
# two-option chooser, carrying the page's investigation type so the chooser's
# Detailed Intake opens on it (owner: "preserve the investigation type when
# known"). The chooser itself holds the one link into /intake/.
HERO_DOORS = {"private": "/get-started/",
              "custody": "/get-started/?service=custody",
              "relationship": "/get-started/?service=relationship"}

def hero_actions(door="private"):
    return f"""  <div class="hero-acts">
    <a class="btn btn-gold" href="tel:{PHONE_LINK}">{ICON_PHONE}Call {PHONE_DISPLAY}</a>
    <a class="btn btn-light" href="{HERO_DOORS[door]}">{ICON_PEN}Start Online Intake</a>
  </div>"""

def esc(t): return html.escape(t, quote=True)

def pick(candidates, limit):
    """First candidate within the limit; shortest if none fit."""
    for c in candidates:
        if len(c) <= limit:
            return c
    return min(candidates, key=len)

def page(p):
    slug, place, kind = p["slug"], p["place"], p["kind"]
    county, detail = p["county"], p["detail"]
    corridor, covers, nearby = p["corridor"], p["covers"], p["nearby"]
    url = f"{DOMAIN}/private-investigator/{slug}/"
    title = pick([
        f"Private Investigator {place}, VA | Cheating & Surveillance",
        f"Private Investigator {place}, VA | Surveillance",
        f"Private Investigator {place}, VA",
    ], 62)
    desc = pick(([p["desc"]] if p.get("desc") else []) + [
        f"Licensed PI covering {covers}. Surveillance, cheating spouse, custody, "
        f"insurance claims and legal support. Free consult: {PHONE_DISPLAY}.",
        f"Licensed PI serving {place}, VA — surveillance, cheating spouse, custody "
        f"and insurance claim work. Free consult: {PHONE_DISPLAY}.",
        f"Licensed private investigator serving {place}, VA. Free consult: {PHONE_DISPLAY}.",
    ], 160)
    area_line = f"{place} and {county}" if county not in ("Central Virginia", "Southside Virginia") else place

    faqs = [
        (f"How much does a private investigator cost in {place}?",
         "Cost depends on the type of case and the hours involved. Surveillance is quoted by the hour, "
         "background research is usually a flat fee, and we quote every case before any work begins — "
         f"with no mileage or travel charge anywhere in our service area, which takes in {covers}. "
         "Call for a free, confidential quote."),
        (f"Can you prove adultery for a divorce case in {place}?",
         "Virginia treats adultery as a fault ground for divorce, and courts apply a high evidentiary "
         "standard — a spouse's own suspicion or testimony is generally not enough on its own, so "
         "independent corroboration matters. We document activity with time-stamped video and detailed "
         "written reports prepared to be usable by your attorney. "
         "We do not give legal advice; your attorney decides how evidence is used."),
        (f"Will my spouse or the subject know I hired an investigator in {place}?",
         "Not from us. Surveillance is covert by design, and our work with you is confidential. "
         "Investigators use unmarked vehicles, keep their distance and never contact the subject. No one "
         "can promise a subject never grows suspicious, but the goal is documentation without any change "
         "in their behavior."),
        (f"How quickly can an investigator get to {place}?",
         f"{place} sits inside our regular service area and is reached on {corridor}, so most cases "
         "can be scheduled within a few days — and urgent matters sooner. Timing often matters more "
         "than people expect: patterns are easiest to document while they are still active."),
        (f"Do you take insurance claim assignments in {place}?",
         "Yes. We work with carriers, third-party administrators, self-insured employers and defense "
         f"firms on claims across {covers} — surveillance, activity documentation and factual "
         "reporting, invoiced against a written authorization. Assignments are submitted through the "
         "secure assignment intake and confirmed in writing before any work begins."),
        (f"Can law firms in {place} open an assignment?",
         "Yes. Attorneys, paralegals and legal departments can open a matter directly, and the firm, "
         "the responsible attorney and the day-to-day contact are recorded separately so all three "
         "stay on the file. Firms are billed by invoice."),
    ]
    # Keep the visible answers and FAQ schema together. The inquiry link
    # belongs to the Bedford answer only, outside the structured answer text.
    inquiry_question = None
    if slug == "bedford-va":
        inquiry_question = "How do I ask about a relationship investigation in Bedford?"
        faqs.insert(1, (inquiry_question,
            "Start with the general area, such as the town of Bedford, Moneta or Smith Mountain Lake, "
            "and the days or times that concern you. If you suspect a cheating spouse, you can ask "
            "about surveillance costs without sharing a full history. Tell us when and how it is safe to reply."))
    elif slug == "lynchburg-va":
        faqs.insert(1, ("Can a Lynchburg private detective help if a case crosses into Forest?",
            "Yes. If a routine starts in Lynchburg and ends in Forest, give us both locations and "
            "the time between them. For an infidelity investigation, a recurring day and time can help "
            "narrow the surveillance hours we quote."))
        faqs.insert(2, ("What should I share about a child custody exchange near Lynchburg?",
            "For an exchange in Madison Heights, Amherst, Rustburg, Appomattox or Altavista, "
            "start with the meeting place, scheduled time and what you need documented. "
            "For example, an investigator can record an observed arrival time and who was present. "
            "Your attorney can advise on the significance of a missed or late exchange."))
    # ASKED EVERYWHERE, ANSWERED HONESTLY. The question used to be omitted on an
    # excluded market, which left the page silent on the one thing a visitor
    # searching "process server <city>" came to ask. The answer is read off
    # PROCESS_MARKETS, so the visible FAQ and its FAQPage twin cannot disagree.
    faqs.insert(4, (f"Do you serve legal papers in {place}?",
                    PROCESS_AREA if p["process"] else PROCESS_EXCLUDED))
    faq_ld = {
        "@context": "https://schema.org", "@type": "FAQPage",
        "mainEntity": [{"@type": "Question", "name": q,
                        "acceptedAnswer": {"@type": "Answer", "text": a}} for q, a in faqs]
    }
    services = ["Surveillance", "Infidelity investigation", "Child custody documentation",
                "Background checks", "Insurance claim investigation", "Legal investigation support"]
    if slug in ("bedford-va", "lynchburg-va"):
        services.append("Cohabitation investigation")
    if p["process"]:
        services.append("Process serving")

    # THE COMMUNITIES THIS PAGE ANSWERS FOR, and the narrower set it may serve
    # papers in. Madison Heights is exactly why these are two lists: it is a real
    # investigation market on the Lynchburg page (and in the homepage areaServed)
    # and it is NOT in PROCESS_MARKETS, so a single areaServed would have offered
    # process service there the moment the page carried a process Offer. This is
    # the homepage's own pattern — the process Offer carries its OWN areaServed —
    # applied one level down (owner, 2026-09-14 §2: firm-wide geography must never
    # silently turn every investigation market into a process-service market).
    communities = p["communities"]
    proc_area = [c for c in communities if c in PROCESS_MARKETS]

    def offer(name):
        o = {"@type": "Offer", "itemOffered": {"@type": "Service", "name": name}}
        if name == "Process serving":
            o["areaServed"] = [{"@type": "Place", "name": f"{c}, Virginia"} for c in proc_area]
        return o
    biz_ld = {
        "@context": "https://schema.org", "@type": "ProfessionalService",
        "name": "Always Precise Investigations, LLC",
        "description": f"Licensed private investigation firm serving {place}, Virginia and the surrounding area since 2014.",
        "telephone": PHONE_LINK, "email": EMAIL, "url": url,
        "areaServed": [{"@type": "Place", "name": f"{c}, Virginia"} for c in communities],
        "address": ADDRESS, "geo": GEO, "openingHoursSpecification": HOURS,
        "foundingDate": "2014", "priceRange": "$$",
        "identifier": {"@type": "PropertyValue", "name": "Virginia DCJS license", "value": "11-9159"},
        "hasOfferCatalog": {
            "@type": "OfferCatalog", "name": f"Investigation services in {place}, Virginia",
            "itemListElement": [offer(n) for n in services]},
        "sameAs": [FACEBOOK, GBP_URL]
    }
    crumb_ld = {
        "@context": "https://schema.org", "@type": "BreadcrumbList",
        "itemListElement": [
            {"@type": "ListItem", "position": 1, "name": "Service areas", "item": f"{DOMAIN}/private-investigator/"},
            {"@type": "ListItem", "position": 2, "name": f"{place}, VA", "item": url}]
    }

    near_html = "".join(
        f'<a href="{DOMAIN}/private-investigator/{n}/">{esc(BY_SLUG[n]["place"])}</a>'
        for n in nearby if n in BY_SLUG)

    inquiry_link = '<a href="/get-started/?service=relationship">Start a confidential relationship inquiry</a>'
    faq_html = "".join(
        f"<h3>{esc(q)}</h3><p>{esc(a)}</p>"
        + (inquiry_link if q == inquiry_question else "")
        for q, a in faqs)

    CARDS = {
        # THE ONE CONTEXTUAL LINK TO THE INFIDELITY PAGE, and it is here because
        # Search Console said so (owner, 2026-09-14). "cheating spouse
        # investigations virginia" drew 67 impressions in 28 days and 63 of them
        # landed on the BEDFORD page rather than the infidelity authority page —
        # because a city page carries this card, an adultery card and an adultery
        # FAQ, while its ONLY link to /infidelity-investigations/ was in the
        # FOOTER, beside Privacy. A boilerplate footer link is not a topical
        # signal. The anchor names the city, so the six differ from each other
        # rather than being one sentence repeated.
        "cheating": ("Cheating &amp; infidelity",
                     "Discreet documentation when you need to know — time-stamped video, written "
                     f'timelines, and photographs. <a href="{DOMAIN}/infidelity-investigations/">'
                     f'How we document infidelity in {esc(place)} &rarr;</a>'),
        "adultery": ("Adultery evidence for divorce", "Dated, time-stamped documentation your attorney can weigh as independent corroboration. How it is used in court is their call."),
        "surv": ("Surveillance", "Covert, documented, and quoted by the hour — no hidden mileage or travel fees in our service area."),
        # THE ONE CONTEXTUAL LINK TO THE CUSTODY PAGE, and it is here for the
        # reason the infidelity link above is: every city page carries a custody
        # card, and its ONLY link to /child-custody-investigations/ was in the
        # FOOTER, beside Privacy. The anchor names the city, so the six differ
        # from each other rather than being one sentence repeated.
        "custody": ("Child custody",
                    "Documentation of conditions, conduct and third-party contact relevant to "
                    f'custody proceedings. <a href="{DOMAIN}/child-custody-investigations/">'
                    f'What a custody investigation documents in {esc(place)} &rarr;</a>'),
        "bg": ("Background checks", "For employers, landlords, volunteer organizations, and personal peace of mind."),
        "ins": ("Insurance claims", "Workers' comp and liability claim surveillance for insurers, employers, and defense attorneys."),
        "legal": ("Legal support", "Surveillance, locate and process support and reporting prepared for law firms and attorneys."),
        # THE PROCESS CARD CARRIES ITS OWN RADIUS. It is the one service whose
        # area is narrower than the firm's, so it says so where it is offered
        # and is absent where it is not — rather than claiming "the area".
        "serve": ("Process serving", PROCESS_CARD),
    }
    order = (["ins", "legal", "surv", "cheating", "adultery", "custody", "bg"]
             if kind == "city" else
             ["cheating", "adultery", "surv", "custody", "ins", "legal", "bg"])
    if p["process"]:
        order.append("serve")
    cards_html = "".join(
        f'<div class="card"><h3>{CARDS[k][0]}</h3><p>{CARDS[k][1]}</p></div>' for k in order)

    note_html = f"  <p>{esc(p['note'])}</p>\n" if p["note"] else ""
    # Investigation coverage only. Process serving keeps its own markets.
    if slug == "bedford-va":
        note_html += ('  <p>We also take cases in Goode. If a former partner may be sharing a home in '
                      'Bedford County, see <a href="/infidelity-investigations/#cohabitation">'
                      'what a cohabitation investigation can document</a> before you request a quote.</p>\n')
    elif slug == "lynchburg-va":
        note_html += ('  <p>We take investigation cases in Evington, including custody exchanges and '
                      '<a href="/infidelity-investigations/#cohabitation">cohabitation investigations</a>. '
                      'If the activity spans Evington and Lynchburg, mention both locations when you call.</p>\n')
    # ONE SENTENCE OR THE OTHER, NEVER BOTH AND NEVER NEITHER. A process market
    # states its coverage; an excluded market states the exclusion. Carrying the
    # availability sentence on an excluded page would read as a claim about that
    # place, and carrying both would imply a case-by-case door the owner's brief
    # forbids (owner, 2026-09-13, final clarity change).
    proc_html = f"  <p>{PROCESS_AREA if p['process'] else PROCESS_EXCLUDED}</p>\n"
    # WHERE THIS LOCALITY SITS IN THE HIERARCHY, said in its own words. The
    # extended markets are kept for coverage and are NOT the core region; saying
    # otherwise would be the fake-familiarity claim one layer up.
    placed = ("It sits in the Greater Lynchburg region, and there is no separate mileage or "
              "travel charge anywhere in it."
              if p["region"] == "greater_lynchburg" else
              "It sits in the wider Central Virginia area we cover beyond the Greater Lynchburg "
              "region, and there is no separate mileage or travel charge anywhere in our service "
              "area.")

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{esc(title)}</title>
<meta name="description" content="{esc(desc)}">
<link rel="canonical" href="{url}">
<meta name="robots" content="max-image-preview:large">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Always Precise Investigations">
<meta property="og:locale" content="en_US">
<meta property="og:url" content="{url}">
<meta property="og:title" content="{esc(title)}">
<meta property="og:description" content="{esc(desc)}">
<meta property="og:image" content="{DOMAIN}/assets/banner1.webp">
<meta property="og:image:alt" content="Always Precise Investigations — licensed private investigators in Virginia">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="{esc(title)}">
<meta name="twitter:description" content="{esc(desc)}">
<meta name="twitter:image" content="{DOMAIN}/assets/banner1.webp">
<meta name="theme-color" content="#10243b">
<link rel="icon" href="/assets/logo-white.webp">
<script type="application/ld+json">{json.dumps(biz_ld)}</script>
<script type="application/ld+json">{json.dumps(faq_ld)}</script>
<script type="application/ld+json">{json.dumps(crumb_ld)}</script>
<link rel="stylesheet" href="{SITE_CSS}">
</head>
<body class="pg has-actions">
{site_header()}

<main id="main">

<div class="hero"><div class="wrap">
  <p class="eyebrow">Serving {esc(place)}, Virginia</p>
  <h1>Private Investigator in {esc(place)}, VA</h1>
  <p class="lede">Licensed, insured, and working in {esc(area_line)} since 2014 — surveillance,
  cheating-spouse and adultery evidence, background checks, custody documentation, insurance claim
  work and investigative support for law firms. Covering {esc(covers)}. Free confidential
  consultation.</p>
{hero_actions()}
</div></div>

<section><div class="wrap">
  <h2>Investigations in {esc(place)}</h2>
  <p>{esc(place)} is {esc(detail)}, reached on {esc(corridor)}. {placed}</p>
  <div class="grid">
    {cards_html}
  </div>
</div></section>

<section><div class="wrap">
  <h2>What we cover from {esc(place)}</h2>
  <p>Our regular service area here takes in {esc(covers)}, reached on {esc(corridor)}.</p>
{note_html}{proc_html}
</div></section>

<section><div class="wrap">
  <h2>Insurance claim investigations in {esc(place)}</h2>
  <p>We take assignments from carriers, third-party administrators, self-insured employers and
  defense firms — surveillance, activity documentation and factual investigative reporting, worked
  to a written authorization and invoiced against it. Nothing is charged at assignment, and rates
  are confirmed with you before the work is accepted.
  <a href="{DOMAIN}/insurance-investigations/">How we work insurance claims in {esc(place)}</a> &middot;
  <a href="{DOMAIN}/intake/?assignment=insurance">Submit an insurance assignment</a></p>
</div></section>

<section><div class="wrap">
  <h2>Support for {esc(place)} law firms and attorneys</h2>
  <p>Attorneys, paralegals and legal departments open a matter through the legal assignment intake,
  which records the firm, the responsible attorney and the day-to-day contact separately and issues
  a request number immediately. Firms are billed by invoice.
  <a href="{DOMAIN}/legal-investigations/">How we support law firms in {esc(place)}</a> &middot;
  <a href="{DOMAIN}/intake/?assignment=legal">Submit a legal assignment</a></p>
</div></section>

<section><div class="wrap">
  <h2>Suspecting a cheating spouse in {esc(place)}</h2>
  <p>Most people who call us about infidelity have already been sure for a while — what they lack is
  something other than their own certainty. That gap matters in Virginia, because adultery is a fault
  ground for divorce here and courts apply a demanding evidentiary standard: a spouse's testimony
  alone is generally not treated as sufficient, and independent corroboration is what makes the
  difference.</p>
  <p>What we provide is documentation, not opinion — dated, time-stamped video and a written report of
  what was observed, prepared so your attorney can use it. What we do not do is trespass, record private
  conversations we have no right to record, place tracking devices on vehicles we have no authority to
  touch, or access accounts. Evidence gathered improperly can be excluded and can create legal exposure
  for the client who asked for it, so we work only by lawful means — and whether any of it is used,
  and how, is a decision for your attorney.</p>
  <p class="disclaim">Nothing here is legal advice. Questions about grounds for divorce, custody, or how
  evidence will be treated in your case belong with a Virginia family-law attorney.</p>
</div></section>

<section><div class="wrap faq">
  <h2>Common questions — {esc(place)}</h2>
  {faq_html}
</div></section>

<section><div class="wrap">
  <h2>Nearby areas we serve</h2>
  <div class="near">{near_html}<a href="{DOMAIN}/private-investigator/">All service areas</a></div>
  <div class="cta">
    <h2>Talk it through, confidentially</h2>
    <p>A first conversation costs nothing and commits you to nothing. We will tell you honestly
    whether an investigation is likely to get you what you need.</p>
    <a class="btn" href="tel:{PHONE_LINK}">Call {PHONE_DISPLAY}</a>
  </div>
</div></section>

</main>

{site_footer()}
<script src="/beacon.js" defer></script>
</body>
</html>
"""
def hub():
    url = f"{DOMAIN}/private-investigator/"
    title = "Private Investigator Near Me | Central Virginia"
    desc = ("Licensed private investigators in Lynchburg, Roanoke, Charlottesville, Danville and "
            "nearby Virginia counties. Free consult: " + PHONE_DISPLAY + ".")
    # The hub used to be a bare row of city names — 221 words and an ItemList,
    # the thinnest page on the site, on the URL aimed at "private investigator
    # near me". Each area now carries what it actually covers and where its
    # cases are heard, so the link says something and the page has a reason to
    # rank on its own rather than only as a signpost.
    def _cards(which):
        return "".join(
            f'<div class="card"><h3><a href="{DOMAIN}/private-investigator/{q["slug"]}/">'
            f'{esc(q["place"])}, VA</a></h3>'
            f'<p>{esc(q["covers"])}. Reached on {esc(q["corridor"])}.</p></div>'
            for q in PLACES if q["region"] == which)
    core_items = _cards("greater_lynchburg")
    wider_items = _cards("central_virginia")
    _wp = [q["place"] for q in PLACES if q["region"] == "central_virginia" and q["process"]]
    _wn = [q["place"] for q in PLACES if q["region"] == "central_virginia" and not q["process"]]
    _join = lambda xs: xs[0] if len(xs) == 1 else " and ".join([", ".join(xs[:-1]), xs[-1]])
    wider_proc = (f"Process service also covers {_join(_wp)}; in {_join(_wn)} we do not offer it."
                  if _wp and _wn else
                  f"Process service also covers {_join(_wp)}." if _wp else
                  "Process service is not offered in these markets.")
    hub_faqs = [
        ("What areas of Virginia do you cover?",
         SERVICE_AREA_PARA + " Beyond that we also cover Roanoke, Farmville, Danville and "
         "Charlottesville for investigation, insurance and legal work, with no separate mileage or "
         "travel charge anywhere in our service area."),
        ("Do you charge travel or mileage to reach my area?",
         "No. Anywhere in the service area listed on this page, travel and mileage are inside the "
         "quoted price rather than added afterwards. The same applies to tolls, parking, database "
         "and record fees, video review and report preparation — the quoted price is the invoiced "
         "price."),
        ("Do you serve legal papers everywhere you investigate?",
         PROCESS_AREA.replace("&mdash;", "—")),
        ("Do you work for insurance carriers and law firms as well as private clients?",
         "Yes — those are three separate intake paths, deliberately. Carriers, third-party "
         "administrators and self-insured employers submit claim assignments; law firms, attorneys "
         "and paralegals open legal matters; private clients start with a free confidential "
         "consultation. Each is handled under its own terms and billing arrangement."),
        # OWNER COPY, 2026-09-15, verbatim. One tuple feeds the visible <h3>/<p>
        # and the FAQPage node below, so the answer a reader sees and the answer
        # in structured data cannot say different things about same-day start.
        ("How soon can someone be out?",
         "In many cases, we can begin as soon as the same day, depending on availability and the "
         "type of assignment. Other matters can usually be scheduled quickly. Timing often "
         "matters, so it is best to call as soon as you know you may need an investigator."),
    ]
    faq_html = "".join(f"<h3>{esc(q)}</h3><p>{esc(a)}</p>" for q, a in hub_faqs)
    ld = {"@context": "https://schema.org", "@type": "ItemList",
          "name": "Central Virginia service areas",
          "itemListElement": [{"@type": "ListItem", "position": i + 1, "name": f'{q["place"]}, VA',
                               "url": f'{DOMAIN}/private-investigator/{q["slug"]}/'}
                              for i, q in enumerate(PLACES)]}
    # The hub carried an ItemList and nothing else — no business entity and no
    # breadcrumb, the only page in this set missing both.
    hub_biz = {
        "@context": "https://schema.org", "@type": "ProfessionalService",
        "name": "Always Precise Investigations, LLC",
        "description": "Licensed private investigation firm serving Central Virginia since 2014.",
        "telephone": PHONE_LINK, "email": EMAIL, "url": url,
        "areaServed": [{"@type": "Place", "name": f'{q["place"]}, Virginia'} for q in PLACES],
        "address": ADDRESS, "geo": GEO, "openingHoursSpecification": HOURS,
        "foundingDate": "2014", "priceRange": "$$",
        "identifier": {"@type": "PropertyValue", "name": "Virginia DCJS license", "value": "11-9159"},
        "sameAs": [FACEBOOK, GBP_URL]}
    hub_faq_ld = {"@context": "https://schema.org", "@type": "FAQPage",
                  "mainEntity": [{"@type": "Question", "name": q,
                                  "acceptedAnswer": {"@type": "Answer", "text": a}}
                                 for q, a in hub_faqs]}
    hub_crumb = {"@context": "https://schema.org", "@type": "BreadcrumbList",
                 "itemListElement": [
                     {"@type": "ListItem", "position": 1, "name": "Always Precise Investigations",
                      "item": f"{DOMAIN}/"},
                     {"@type": "ListItem", "position": 2, "name": "Service areas", "item": url}]}
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{esc(title)}</title>
<meta name="description" content="{esc(desc)}">
<link rel="canonical" href="{url}">
<meta name="robots" content="max-image-preview:large">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Always Precise Investigations">
<meta property="og:locale" content="en_US">
<meta property="og:url" content="{url}">
<meta property="og:title" content="{esc(title)}">
<meta property="og:description" content="{esc(desc)}">
<meta property="og:image" content="{DOMAIN}/assets/banner1.webp">
<meta property="og:image:alt" content="Always Precise Investigations — licensed private investigators in Virginia">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="{esc(title)}">
<meta name="twitter:description" content="{esc(desc)}">
<meta name="twitter:image" content="{DOMAIN}/assets/banner1.webp">
<meta name="theme-color" content="#10243b">
<link rel="icon" href="/assets/logo-white.webp">
<script type="application/ld+json">{json.dumps(ld)}</script>
<script type="application/ld+json">{json.dumps(hub_biz)}</script>
<script type="application/ld+json">{json.dumps(hub_faq_ld)}</script>
<script type="application/ld+json">{json.dumps(hub_crumb)}</script>
<link rel="stylesheet" href="{SITE_CSS}">
</head>
<body class="pg has-actions">
{site_header("/private-investigator/")}

<main id="main">

<div class="hero"><div class="wrap">
  <p class="eyebrow">Central Virginia</p>
  <h1>Looking for a private investigator near you?</h1>
  <p class="lede">We are licensed and insured in Virginia and have worked Central Virginia since 2014 —
  from Lynchburg and Roanoke to Charlottesville, Danville, Farmville and the counties in between. Pick
  your area below, or simply call; the first conversation is free and confidential.</p>
{hero_actions()}
</div></div>

<section><div class="wrap">
  <h2>What we handle</h2>
  <p><a href="{DOMAIN}/infidelity-investigations/">Infidelity and adultery documentation</a>,
  covert surveillance,
  <a href="{DOMAIN}/child-custody-investigations/">child-custody evidence</a>, background
  checks, <a href="{DOMAIN}/insurance-investigations/">workers' compensation and auto-claim investigation</a>,
  and process serving. Surveillance is quoted
  by the hour with no hidden mileage or travel fees anywhere in the service area below.</p>
  <p>We also work two sides of the business that are not private-client matters at all:
  <a href="{DOMAIN}/insurance-investigations/">insurance claim assignments</a> for carriers,
  third-party administrators, self-insured employers and defense firms, and
  <a href="{DOMAIN}/legal-investigations/">investigative support for law firms and attorneys</a>.
  Each has its own intake and its own billing arrangement.</p>
  <p>Virginia treats adultery as a fault ground for divorce and holds it to a demanding evidentiary
  standard, which is why independent documentation matters so much more here than a spouse's own
  certainty. Every report is written to be usable by your attorney.</p>
  <p class="disclaim">Nothing on this site is legal advice — questions about your case belong with a
  Virginia attorney.</p>
</div></section>

<section><div class="wrap">
  <h2>Greater Lynchburg region</h2>
  <p>{SERVICE_AREA_PARA}</p>
  <div class="grid">{core_items}</div>
</div></section>

<section><div class="wrap">
  <h2>Wider Central Virginia</h2>
  <p>We also cover these Central Virginia markets for investigation, insurance and legal work,
  quoted with no separate travel or mileage charge. {wider_proc}</p>
  <div class="grid">{wider_items}</div>
</div></section>

<section><div class="wrap faq">
  <h2>Common questions</h2>
  {faq_html}
</div></section>

<section><div class="wrap">
  <div class="cta">
    <h2>Not sure whether you need an investigator?</h2>
    <p>Call and describe the situation. We will tell you honestly whether an investigation is likely to
    get you what you need — and if it is not, we will say so.</p>
    <a class="btn" href="tel:{PHONE_LINK}">Call {PHONE_DISPLAY}</a>
  </div>
</div></section>

</main>

{site_footer("/private-investigator/")}
<script src="/beacon.js" defer></script>
</body>
</html>
"""

def main():
    os.makedirs("private-investigator", exist_ok=True)
    open("private-investigator/index.html", "w").write(hub())
    for p in PLACES:
        d = os.path.join("private-investigator", p["slug"])
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, "index.html"), "w").write(page(p))

    # Dropping a place from PLACES has to remove its page too — otherwise the
    # folder stays behind and keeps serving a service area we no longer cover,
    # invisibly, because it is gone from the sitemap and the hub.
    for name in sorted(os.listdir("private-investigator")):
        d = os.path.join("private-investigator", name)
        if os.path.isdir(d) and name not in BY_SLUG:
            for f in os.listdir(d):
                os.remove(os.path.join(d, f))
            os.rmdir(d)
            print(f"removed retired location page: {name}")
    # sitemap
    # The sitemap is regenerated wholesale below, so every non-generated page has
    # to be listed here too — otherwise a rebuild silently drops it. The three
    # service pages are hand-written and live outside PLACES.
    # Dec 12: callback link on Home, service-specific mobile intake on both
    # private service pages, and legal references on Infidelity.
    private_revision = max(CONTENT_REVISED, "2026-12-12")
    # Dec 17: Home gained the video reel; both service pages gained new sections.
    service_revision = max(private_revision, "2026-12-17")
    # Dec 11: the six city pages and Insurance dropped wording that
    # promised outcomes or admissibility ("holds up", "meeting the standard
    # Virginia courts expect", "No." to "will they know?"). Only those move.
    claims_revision = max(CONTENT_REVISED, "2026-12-11")
    # Search questions added to three service pages (SEO.md section 16).
    faq_revision = "2026-12-28"
    urls = [(f"{DOMAIN}/", "1.0", "monthly", service_revision),
            (f"{DOMAIN}/infidelity-investigations/", "0.9", "monthly", faq_revision),
            (f"{DOMAIN}/child-custody-investigations/", "0.9", "monthly", faq_revision),
            (f"{DOMAIN}/insurance-investigations/", "0.9", "monthly", faq_revision),
            (f"{DOMAIN}/insurance-investigations/vendor-information/", "0.5", "yearly", CONTENT_REVISED),
            # Legal is hand-written like the three service pages above it, and it is
            # MEANT TO BE INDEXED (Unit 37A). It was added to sitemap.xml by hand and
            # never added here, so the next regeneration would have dropped it — and
            # test-deploy.mjs asserts it is present, so the FAILING GUARD WOULD HAVE
            # FROZEN THE WHOLE SITE DEPLOY, exactly as on 2026-08-14. A page that is
            # not in this list is not in the sitemap after the next rebuild.
            (f"{DOMAIN}/legal-investigations/", "0.9", "monthly", CONTENT_REVISED),
            (f"{DOMAIN}/private-investigator/", "0.9", "monthly", CONTENT_REVISED)]
    urls += [(f'{DOMAIN}/private-investigator/{q["slug"]}/', "0.8", "monthly",
              max(claims_revision, "2026-12-17") if q["slug"] in ("bedford-va", "lynchburg-va") else claims_revision)
             for q in PLACES]
    body = "".join(
        f"  <url>\n    <loc>{u}</loc>\n    <lastmod>{m}</lastmod>\n"
        f"    <changefreq>{c}</changefreq>\n    <priority>{p}</priority>\n  </url>\n"
        for u, p, c, m in urls)
    open("sitemap.xml", "w").write(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n' + body + "</urlset>\n")
    print(f"built hub + {len(PLACES)} location pages; sitemap has {len(urls)} urls")

if __name__ == "__main__":
    main()
