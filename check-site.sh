#!/bin/sh
# Check the site: the things that have actually broken here, asserted rather than eyeballed.
#
# Written 2026-10-31 after two defects that had both shipped live and that no check could have
# caught, because the repo had no check beyond stamp-assets.sh.
#
#   The nav list exists twice on every page, header and mobile menu, and the alternating red hover
#   is positional. In 2026-09 the two copies disagreed on two pages and shipped; the verification
#   then compared only .nav-links and went green. On 2026-10-31 the copies agreed within each page
#   and the PAGES disagreed with each other: index.html carried an "Open source" item that the
#   seven subpages did not. Both are the same defect, so both are checked here: header against
#   mobile within a page, and every page against index.html.
#
#   site.js was never stamped, so six pages served a token from an older build while three served
#   the right one. Tokens are now counted across every page rather than sampled from the first one
#   grep reaches.
#
# Run with --local to skip everything needing the network. Exit 0 if every check passes, 1 if any
# fails, so it can gate a push.
set -u
cd "$(dirname "$0")"

SITE="https://i-ops.dev"
LIVE=1
[ "${1:-}" = "--local" ] && LIVE=0

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
run() { if "$@"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); fi; }

echo "--- the two nav copies, on every page ---"
# Parsed from the DOM, never from indentation: the 2026-09 script anchored on an unindented
# </div>, two pages closed that block indented, and it silently rewrote nothing.
run python3 - <<'PY'
import sys, glob
from html.parser import HTMLParser

class Nav(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.depth = {}          # which container we are inside -> nesting depth
        self.out = {"nav-links": [], "mobile-menu": []}
        self.grab = None
    def handle_starttag(self, tag, attrs):
        cls = dict(attrs).get("class", "").split()
        for key in self.out:
            if key in cls and key not in self.depth:
                self.depth[key] = 0
        for key in list(self.depth):
            self.depth[key] += 1
        if tag == "a" and self.depth:
            self.grab = [k for k in self.depth]
    def handle_endtag(self, tag):
        for key in list(self.depth):
            self.depth[key] -= 1
            if self.depth[key] == 0:
                del self.depth[key]
    def handle_data(self, data):
        if self.grab and data.strip():
            for k in self.grab:
                self.out[k].append(data.strip())
            self.grab = None

def navs(path):
    p = Nav(); p.feed(open(path, encoding="utf-8").read())
    return p.out["nav-links"], p.out["mobile-menu"]

ref_header, _ = navs("index.html")
# RECURSIVE on purpose. This used to be three fixed globs reaching two directories deep, so
# open-source/assurance/welcome/index.html - three deep - was never checked at all: no nav check,
# no asset-token check, no third-party check, and the totals still printed a confident pass. A
# checker that silently skips a new page is the same defect as a test that asserts nothing, and it
# gets quieter the more the site grows. Depth is no longer a thing anyone has to remember.
every = sorted(
    f for f in (glob.glob("*.html") + glob.glob("**/index.html", recursive=True)
                + glob.glob("**/*.html", recursive=True))
    if not f.startswith(("vendor/", "uploads/", "fonts/", "assets/"))
)
every = sorted(set(every))
src = {f: open(f, encoding="utf-8").read() for f in every}
pages = [f for f in every if 'class="nav-links"' in src[f]]
bad = []

# A page selected by nav-links alone is a page that disappears from this check the moment it loses
# its nav, and silence then looks exactly like a pass. So the three parts of the chrome are held
# together: a page with the site header has all of nav-links, mobile-menu and the burger that opens
# it, or none of them. None of them is what the gated early-release pages have on purpose -- brand
# and "Back to site", no nav -- and that stays legal without naming them here, because a list of
# exceptions goes stale and an invariant does not.
for f in every:
    has = ['class="nav-links"' in src[f], 'class="mobile-menu"' in src[f], 'class="burger"' in src[f]]
    if 'class="nav" id="nav"' in src[f] and any(has) and not all(has):
        bad.append(f"{f}: has only part of the header chrome "
                   f"(nav-links={has[0]}, mobile-menu={has[1]}, burger={has[2]})")

for f in pages:
    header, mobile = navs(f)
    if header != ref_header:
        bad.append(f"{f}: header {header} != index.html {ref_header}")
    # The mobile menu is the header list plus page-specific extras appended after it.
    if mobile[:len(header)] != header:
        bad.append(f"{f}: mobile menu does not start with its own header list\n          header {header}\n          mobile {mobile[:len(header)]}")
for b in bad:
    print(f"  FAIL  {b}")
if not bad:
    print(f"  PASS  {len(pages)} of {len(every)} pages carry a nav: header == index, mobile starts with header")
    print(f"  PASS  {len(every) - len(pages)} pages carry no nav, and none carries only part of one")
sys.exit(1 if bad else 0)
PY

echo "--- asset tokens are the current content hash, on every page ---"
stale() {
  grep -rhoE "$1\?v=[A-Za-z0-9]+" --include='*.html' . 2>/dev/null \
    | sed 's/.*v=//' | grep -vx "$2" | wc -l | tr -d ' '
}
CSS=$(shasum -a 256 site.css | cut -c1-10)
SJS=$(shasum -a 256 site.js | cut -c1-10)
FJS=$(shasum -a 256 forms.js | cut -c1-10)
OJS=$(shasum -a 256 vendor/thinking-orbs/orb.js | cut -c1-10)
for pair in "site\\.css:$CSS" "site\\.js:$SJS" "forms\\.js:$FJS" "orb\\.js:$OJS" \
            "favicon\\.svg:$CSS" "apple-touch-icon\\.png:$CSS"; do
  a="${pair%:*}"; want="${pair##*:}"; n=$(stale "$a" "$want")
  [ "$n" = "0" ] && ok "$(echo "$a" | tr -d '\\') all current ($want)" \
                 || bad "$(echo "$a" | tr -d '\\') has $n token(s) that are not $want — run ./stamp-assets.sh"
done

echo "--- agents.md and /agents/ say the same things ---"
run python3 - <<'PY'
import re, sys
md = open("agents.md", encoding="utf-8").read()
ht = open("agents/index.html", encoding="utf-8").read()
md_h = re.findall(r'^##\s+(.+)$', md, re.M)
ht_h = [re.sub(r'<[^>]+>', '', h).strip() for h in re.findall(r'<h2[^>]*>(.*?)</h2>', ht, re.S)]
md_b = len(re.findall(r'^- ', md[md.find("## What we do not claim"):].split("## Contact")[0], re.M))
ht_b = ht[ht.find("What we do not claim"):].split("<h2")[0].count("<li>")
bad = []
if md_h != ht_h:
    bad.append(f"section headings differ\n          agents.md     {md_h}\n          agents/index  {ht_h}")
if md_b != ht_b:
    bad.append(f'"what we do not claim" has {md_b} bullets in agents.md and {ht_b} in agents/index.html')
for b in bad: print(f"  FAIL  {b}")
if not bad: print(f"  PASS  {len(md_h)} sections and {md_b} bullets, in both")
sys.exit(1 if bad else 0)
PY

echo "--- the figures carry their window, and the promise keeps its qualifier ---"
# Three number defects shipped to this site and none of them was a typo.
#
#   A download stat that was arithmetically true was removed on 2026-11-18 because seven packages
#   growing within 3.4% of each other is one automated process, not seven choices. Its absence is
#   now asserted, because the easiest way for it to come back is somebody finding it in git log.
#
#   Both Anthropic figures rendered with no time window on 2026-11-19 while an HTML comment three
#   lines above them claimed "the window is stated rather than left for the reader to assume it is
#   all-time". It was stated in the comment. A reason written where the reader cannot see it is not
#   a disclosure, and a comment asserting otherwise is how it survived a week.
#
#   The published pricing sentence is narrow on purpose: "there is no paid tier to upgrade to
#   TODAY". Drop the qualifier and it becomes a promise about the future that nobody can keep. So
#   the qualifier is checked rather than trusted to survive a copy edit.
#
# Figures are matched in RENDERED text with comments, scripts and styles removed, because the first
# version of this grep read a page as broken when the page was right -- `last 90&nbsp;days` does not
# match `90 days` until the entities are unescaped.
run python3 - <<'PY'
import re, html, glob, sys

def visible(path):
    s = open(path, encoding="utf-8").read()
    s = re.sub(r"<!--.*?-->", " ", s, flags=re.S)
    s = re.sub(r"<(script|style)\b.*?</\1>", " ", s, flags=re.S | re.I)
    s = re.sub(r"<[^>]+>", " ", s)
    return re.sub(r"\s+", " ", html.unescape(s))

def blocks(path):
    """Visible text per block element, not per character radius.

    The first version of this asked whether the window appeared within 200 characters of the
    figure. It passed with the window DELETED, because the hero prints two figures side by side
    and the survivor's "in 90 days" sat inside the radius of the one that had lost its own. A
    proximity test is satisfied by somebody else's qualifier. Found by deleting the window and
    watching the check stay green, which is the only way that defect is visible.
    """
    s = open(path, encoding="utf-8").read()
    s = re.sub(r"<!--.*?-->", " ", s, flags=re.S)
    s = re.sub(r"<(script|style)\b.*?</\1>", " ", s, flags=re.S | re.I)
    parts = re.split(r"(?=<(?:li|p|h[1-6]|td|figcaption|blockquote|dd|dt)\b)", s, flags=re.I)
    out = []
    for part in parts:
        t = re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", part))).strip()
        if t:
            out.append(t)
    return out

# figure -> the thing that must appear within 200 characters of it
WINDOWED = {"236,823": r"90 ?day", "1,009": r"90 ?day"}
BANNED = {
    r"free forever": "an unqualified promise about the future",
    r"forever free": "an unqualified promise about the future",
    r"always free": "an unqualified promise about the future",
    r"30,000": "the download stat removed on 2026-11-18, with its reason, from index.html",
    r"\bis sandboxed\b": 'unqualified; third-party tools run contained, the app is not sandboxed',
    r"fully sandboxed": 'unqualified; third-party tools run contained, the app is not sandboxed',
    # --- removed 2026-11-25 when Ashwinth decided assurance gets a real sign-in. -----------------
    # These are listed individually rather than as a pattern because "never will" appears on the
    # home page on purpose, about our own model, and that promise is one he has chosen to keep.
    # What is banned is the specific set of sentences the sign-in decision falsified, so they
    # cannot drift back in the next copy pass the way "30,000" did.
    #
    # The reason this check exists at all: an OSS session wrote "an account never gates a check...
    # permanently" into a plan TWO BULLETS ABOVE its own rule forbidding sentences that become
    # lies, in the same sitting. Stating a rule makes a reader -- including its author -- assume
    # it was applied. A grep does not assume.
    r"never gates a check": "removed 2026-11-25; an account may gate a project surface now",
    r"no account, no network": "the convenience claim; the boundary claim replaced it",
    r"not needed to run anything": "removed 2026-11-25; say what is read and sent instead",
    r"no account to close": "removed 2026-11-25; there is an account, and a link that deletes it",
    r"no network request of any kind": "signing in is a network request",
}
bad, checked = [], 0
for f in sorted(glob.glob("**/*.html", recursive=True)):
    v = visible(f)
    for fig, window in WINDOWED.items():
        for block in blocks(f):
            if fig not in block:
                continue
            checked += 1
            if not re.search(window, block, re.I):
                bad.append(f'{f}: "{fig}" appears with no time window in its own block\n'
                           f'          ...{block.strip()[:150]}...')
    for pat, why in BANNED.items():
        for m in re.finditer(pat, v, re.I):
            bad.append(f'{f}: "{m.group(0)}" -- {why}\n'
                       f'          ...{v[max(0,m.start()-70):m.start()+70].strip()}...')
    for m in re.finditer(r"no paid tier", v, re.I):
        checked += 1
        tail = v[m.end():m.end() + 45]
        if "today" not in tail.lower():
            bad.append(f'{f}: "no paid tier" is not qualified with "today" within 45 chars\n'
                       f'          ...{v[m.start():m.start()+100].strip()}...')
for b in bad:
    print(f"  FAIL  {b}")
if not bad:
    print(f"  PASS  {checked} figure and promise occurrences, each carrying its qualifier")
sys.exit(1 if bad else 0)
PY

echo "--- every generated page still matches its generator ---"
# WHY THIS EXISTS, and it is a live production regression rather than a hypothetical.
#
# On 2026-11-25 products/index.html was edited BY HAND to remove a claim a product decision had
# falsified. The fix was real and was verified. Hours later an unrelated change regenerated that
# page from gen_site_pages.py, which still held the old sentence, and the site shipped to
# production with the claim restored.
#
# Both verifications in between were honest and both were useless. A whole-site sweep called the
# file clean -- it WAS clean when the sweep ran. check-site.sh passed -- the phrase was not banned
# yet. Nothing could see a fix being undone, and the file's own "GENERATED by scripts/..." comment
# was read straight past, which is the point: a warning in a comment is not a control.
#
# So: regenerate each one and compare. If a generated page has been hand-edited, its generator
# produces something different and this fails by name. The fix is always to edit the generator.
#
# The two stubs here declare nothing about being generated, so they are listed explicitly rather
# than discovered by grepping for the comment -- the comment is exactly what cannot be trusted.
run python3 - <<'GEN'
import io, os, re, subprocess, sys

SCRIPTS = os.environ.get("IOPS_SCRIPTS", "/Users/ashwinthreddy/I-Ops/scripts")
GENERATED = {
    "the-problem/index.html":            "gen_site_pages.py",
    "products/index.html":               "gen_site_pages.py",
    "duly/index.html":                   "gen_site_pages.py",
    "open-source/index.html":            "gen_site_pages.py",
    "assurance/use-cases/index.html":    "gen_usecases.py",
    "assurance/how-it-works/index.html": "gen_how_it_works.py",
}

if not os.path.isdir(SCRIPTS):
    print("  PASS  skipped: generators not present at %s" % SCRIPTS)
    sys.exit(0)

# gen_usecases stamps today's date into a comment, so a byte comparison would fail every day after
# the one it was generated on. Normalise that one line rather than drop the provenance.
DATED = re.compile(rb"GENERATED from [^\n]*? on \d{4}-\d{2}-\d{2}\.")
def norm(b):
    return DATED.sub(b"GENERATED on A DATE.", b)

before, bad = {}, []
for f in GENERATED:
    if not os.path.exists(f):
        print("  FAIL  %s is listed as generated but does not exist" % f)
        sys.exit(1)
    before[f] = io.open(f, "rb").read()

try:
    for g in sorted(set(GENERATED.values())):
        r = subprocess.run([sys.executable, "-I", os.path.join(SCRIPTS, g)],
                           capture_output=True, text=True)
        if r.returncode:
            tail = r.stderr.strip().splitlines()[-1] if r.stderr.strip() else str(r.returncode)
            bad.append("%s failed to run: %s" % (g, tail))
    for f, g in sorted(GENERATED.items()):
        if norm(io.open(f, "rb").read()) != norm(before[f]):
            bad.append("%s does not match what %s produces -- it was edited by hand, and the "
                       "next run of %s would revert that edit. Fix %s instead." % (f, g, g, g))
finally:
    for f, b in before.items():
        io.open(f, "wb").write(b)

for b in bad:
    print("  FAIL  %s" % b)
if not bad:
    print("  PASS  %d generated pages match their generators" % len(GENERATED))
sys.exit(1 if bad else 0)
GEN

# Above the live section because it needs no network: below it, `--local` skipped it, so an embed could
# only be caught after it was published.
echo "--- no page asks a third party for anything ---"
# Tags are joined onto one line first: a <video> with its poster on the next line was invisible to a
# line-by-line grep, and so was <video> itself, which the list did not name.
EXT=$(find . -name '*.html' -not -path './node_modules/*' -exec cat {} + | tr '\n' ' ' \
      | grep -oE '<(script|link|img|iframe|source|video|audio|track|embed|object)[^>]*' \
      | grep -oE '(src|href|poster|data)="https?://[^"]*"' | grep -v 'i-ops\.dev' | sort -u)
if [ -z "$EXT" ]; then ok "every stylesheet, script, icon, image and video is same-origin"
else bad "off-site resource request(s):"; printf '          %s\n' $EXT; fi


echo "--- every file a page plays or shows is one that gets published ---"
# assets/ is git-ignored, so a video put there worked on this machine and would have been missing live.
run python3 - <<'PYEOF'
import glob, html, re, subprocess, sys
tracked = set(subprocess.run(["git", "ls-files", "-co", "--exclude-standard"], capture_output=True, text=True).stdout.split("\n"))
missing, seen = [], 0
for page in subprocess.run(["git", "ls-files", "*.html"], capture_output=True, text=True).stdout.split("\n"):
    if not page:
        continue
    text = re.sub(r"<!--.*?-->", "", open(page, encoding="utf-8").read(), flags=re.S)
    for tag in re.findall(r"<(?:video|source|img|audio|track)\b[^>]*>", text):
        for url in re.findall(r'(?:src|poster)="(/[^"?#]+)', tag):
            seen += 1
            if html.unescape(url).lstrip("/") not in tracked:
                missing.append(f"{page}: {url}")
for one in sorted(set(missing)):
    print(f"          {one}")
print(f"  {'FAIL' if missing or not seen else 'PASS'}  {seen} media reference(s), {len(set(missing))} of them not published")
sys.exit(bool(missing) or not seen)
PYEOF

if [ "$LIVE" = "0" ]; then
  echo; echo "===== $PASS passed, $FAIL failed (local only) ====="
  [ "$FAIL" -eq 0 ] || exit 1
  exit 0
fi

echo "--- the live site is serving what is committed here ---"
# The hash is the question; the headers only explain a failure. An earlier version of this asserted
# that every file carried the SAME last-modified as the home page, on the theory that it pinned the
# deploy. It does not: Pages writes a deploy's files over a second or two, so a healthy deploy spans
# several timestamps -- 23:54:22 to 23:54:23 on 2026-10-31 -- and ten files whose bytes were correct
# were reported as coming from an earlier deploy. A check that fails on a correct site is worse than
# no check, because the next real failure reads as more of the same.
#
# What the timestamp is good for is explaining a mismatch. A query string does NOT bust the cache
# here: Pages fronts with Fastly at max-age=600, keyed on path. So a new page goes live before an
# edit to an existing page does, and right after a push an edge can still hold the previous copy.
#
# The set of files to check is derived from git, not listed here. It used to be a hand-written set
# -- the HTML pages plus four text files -- which left og-card.png unverified, and that is the image
# every page advertises as its og:image and the one asset third parties fetch most. Both icons,
# site.css, site.js, forms.js, orb.js and all four font files were unlisted too: a font that failed
# to deploy would have taken the typeface off every page while this check still reported everything
# passing. A hand-written set is the same defect as reading one copy of the nav or one asset token,
# and it goes stale the first time somebody adds a file. Pages serves the whole repository, dotfiles
# included -- checked, not assumed -- so every tracked file is fetched at its own path, and each
# index.html is fetched again at the clean URL the site actually links to, since directory-index
# serving could break while /about/index.html still answered.
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
TAB=$(printf '\t')
git ls-files > "$TMP/files"
: > "$TMP/urls"
while read -r f; do
  printf '%s\t%s\n' "/$f" "$f" >> "$TMP/urls"
  case "$f" in
    index.html)   printf '%s\t%s\n' "/" "$f" >> "$TMP/urls" ;;
    */index.html) printf '%s\t%s\n' "/${f%index.html}" "$f" >> "$TMP/urls" ;;
  esac
done < "$TMP/files"
sort -u -o "$TMP/urls" "$TMP/urls"

MATCH=0
while IFS="$TAB" read -r url f; do
  code=$(curl -s -o "$TMP/body" -D "$TMP/head" -w '%{http_code}' "$SITE$url" < /dev/null)
  if [ "$code" != "200" ]; then bad "$url returned $code (expected to serve $f)"; continue; fi
  if [ "$(shasum -a 256 "$TMP/body" | cut -d' ' -f1)" = "$(shasum -a 256 "$f" | cut -d' ' -f1)" ]; then
    MATCH=$((MATCH+1))
  else
    lm=$(grep -i '^last-modified:' "$TMP/head" | cut -d' ' -f2- | tr -d '\r')
    age=$(grep -i '^age:' "$TMP/head" | cut -d' ' -f2- | tr -d '\r')
    bad "$url does not match $f (last-modified $lm, cache age ${age:-0}s; within 600s of a push an edge may still hold the previous copy)"
  fi
done < "$TMP/urls"
# One line, with both numbers in it, so the denominator is visible. A check whose scope can shrink
# without the summary changing is the hole this whole section was rewritten to close.
[ "$MATCH" = "$(wc -l < "$TMP/urls" | tr -d ' ')" ] \
  && ok "$MATCH URLs over $(wc -l < "$TMP/files" | tr -d ' ') tracked files, every byte matching" \
  || echo "  ....  $MATCH of $(wc -l < "$TMP/urls" | tr -d ' ') URLs matched"

echo
echo "===== $PASS passed, $FAIL failed ====="
[ "$FAIL" -eq 0 ] || exit 1
