"""Checks that the documentation matches the code.

Run from the repository root: python3 -m unittest discover -s .github/tests -v

The environment variables and the routes are read from the Go sources, so a
variable or route added without a line in the docs, or a line left behind after
one is removed, fails here. Only the standard library is used.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
README = ROOT / "README.md"
DOCS = [README, *sorted((ROOT / "docs").glob("*.md"))]
BACKEND = ROOT / "backend"

# Variables read by the build, not by the server. Each must really be read there.
BUILD_VARS = {"TEMPO_ALLOW_DEBUG_SIGNING": ROOT / "frontend/android/app/build.gradle.kts"}
ENV_NAME = re.compile(r"\b(?:TEMPO_[A-Z0-9_]+|MUSIC_DIR|DB_PATH)\b")


def read(path):
    return Path(path).read_text(encoding="utf-8")


def go_sources():
    return [p for p in BACKEND.rglob("*.go") if not p.name.endswith("_test.go")]


def server_env():
    """The variables the server reads, and which of them hold a secret."""
    names, secrets = set(), set()
    for path in go_sources():
        src = read(path)
        names.update(re.findall(r'getenv\("([A-Z0-9_]+)"\)', src))
        # const EnvCacheDir = "TEMPO_TRANSCODE_CACHE_DIR"
        names.update(re.findall(r'\bEnv\w+\s*=\s*"([A-Z0-9_]+)"', src))
        for name in re.findall(r'readSecret\(getenv,\s*"([A-Z0-9_]+)"\)', src):
            secrets.add(name)
            names.update({name, name + "_FILE"})
    return names, secrets


def compose_env():
    """The variables docker-compose.yml reads from the shell or .env."""
    return set(re.findall(r"\$\{([A-Z][A-Z0-9_]*)", read(ROOT / "docker-compose.yml")))


def routes():
    """{(method, path): auth} with auth one of none, session, admin.

    A route that exists with and without the /api/v1 prefix is listed without
    it; a route that exists only under /api/v1 keeps the prefix.
    """
    kinds = {
        "handle": ("session", False, True),
        "handleV1": ("session", True, False),
        "handleBoth": ("session", True, True),
        "publicBoth": ("none", True, True),
        "publicV1": ("none", True, False),
        "adminBoth": ("admin", True, True),
        "adminV1": ("admin", True, False),
    }
    full = {}
    src = read(BACKEND / "internal/api/router.go")
    for kind, method, path in re.findall(r'a\.(\w+)\("([A-Z]+) (/[^"]*)"', src):
        auth, v1, bare = kinds[kind]
        if bare:
            full[(method, path)] = auth
        if v1:
            full[(method, "/api/v1" + path)] = auth
    out = {}
    for (method, path), auth in full.items():
        if path.startswith("/api/v1") and (method, path[len("/api/v1"):]) in full:
            continue
        out[(method, path)] = auth
    return out, full


def slug(heading):
    """The anchor GitHub gives a heading."""
    text = re.sub(r"[`*_]", "", heading.strip().lower())
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


def headings(path):
    return [m.group(2) for m in re.finditer(r"^(#{1,6})\s+(.*?)\s*$", read(path), re.M)]


def table_rows(text, first_header):
    """Rows of the first table whose header starts with first_header, as lists of cells."""
    lines = text.splitlines()
    for i, line in enumerate(lines):
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.startswith("|") and cells and cells[0] == first_header:
            rows = []
            for row in lines[i + 2:]:
                if not row.startswith("|"):
                    break
                # A pipe inside backticks, such as in `a|b`, is not a column break.
                rows.append([c.strip() for c in re.split(r"(?<!\\)\|", row.strip()[1:-1])])
            return cells, rows
    return None, []


def strip_wildcards(text):
    """Drop prose such as TEMPO_ASSISTANT_*, which names a family, not a variable."""
    return re.sub(r"TEMPO_[A-Z0-9_]*\*", "", text)


def strip_code_fences(text):
    return re.sub(r"```.*?```", "", text, flags=re.S)


class Environment(unittest.TestCase):
    def setUp(self):
        self.names, self.secrets = server_env()
        text = read(README)
        self.header, self.rows = table_rows(text, "Variable")
        self.table = {}
        for row in self.rows:
            self.table[row[0].strip("`")] = row

    def test_the_extraction_finds_the_known_variables(self):
        # Guards the regexes: if the code is written differently, this fails
        # instead of the checks below passing on an empty set.
        for name in ("MUSIC_DIR", "DB_PATH", "TEMPO_PORT", "TEMPO_TRUSTED_PROXIES",
                     "TEMPO_ASSISTANT_PROVIDER", "TEMPO_ASSISTANT_API_KEY_FILE",
                     "TEMPO_TRANSCODE_CACHE_MAX", "TEMPO_ADMIN_PASSWORD_FILE"):
            self.assertIn(name, self.names)
        self.assertGreaterEqual(len(self.names), 18)

    def test_table_has_default_secret_and_description_columns(self):
        self.assertEqual(self.header[:4], ["Variable", "Default", "Secret", "What"])

    def test_every_server_variable_is_in_the_table(self):
        missing = sorted(self.names - set(self.table))
        self.assertEqual(missing, [], "variables the server reads but the README table lacks")

    def test_table_names_no_variable_the_server_does_not_read(self):
        known = self.names | compose_env()
        extra = sorted(set(self.table) - known)
        self.assertEqual(extra, [])

    def test_secrets_are_marked_and_have_a_file_form(self):
        for name in self.secrets:
            self.assertTrue(self.table[name][2].lower().startswith("yes"), name)
            self.assertTrue(self.table[name + "_FILE"][2].lower().startswith("yes"), name + "_FILE")
        self.assertTrue(self.table["TEMPO_ADMIN_PASSWORD_FILE"][2].lower().startswith("yes"))

    def test_only_secrets_are_marked_secret(self):
        secret_like = self.secrets | {n + "_FILE" for n in self.secrets} | {"TEMPO_ADMIN_PASSWORD_FILE"}
        for name, row in self.table.items():
            if name in self.names:
                self.assertEqual(row[2].lower().startswith("yes"), name in secret_like, name)

    def test_every_row_has_a_default_and_a_description(self):
        for name, row in self.table.items():
            self.assertTrue(row[1], name + " has no default")
            self.assertTrue(row[3], name + " has no description")

    def test_defaults_match_the_code(self):
        config = read(BACKEND / "internal/config/config.go")
        self.assertIn('DBPath: "./tempo.db"', config)
        self.assertIn("Port: 8081", config)
        self.assertIn("`./tempo.db`", self.table["DB_PATH"][1])
        self.assertIn("`8081`", self.table["TEMPO_PORT"][1])
        assistant = read(BACKEND / "internal/config/assistant.go")
        for model in re.findall(r'Default\w+Model\s*=\s*"([^"]+)"', assistant):
            self.assertIn(model, self.table["TEMPO_ASSISTANT_MODEL"][1])
        self.assertIn("DefaultMonthlyBudgetUSD = 5", assistant)
        self.assertIn("`5`", self.table["TEMPO_ASSISTANT_MONTHLY_BUDGET_USD"][1])
        transcode = read(BACKEND / "internal/transcode/config.go")
        self.assertIn("2 << 30", transcode)
        self.assertIn("`2G`", self.table["TEMPO_TRANSCODE_CACHE_MAX"][1])

    def test_no_document_names_an_unknown_variable(self):
        known = self.names | compose_env() | set(BUILD_VARS)
        for path in DOCS:
            found = set(ENV_NAME.findall(strip_wildcards(read(path))))
            self.assertEqual(sorted(found - known), [], f"{path.name} names a variable that does not exist")

    def test_build_variables_are_really_read(self):
        for name, path in BUILD_VARS.items():
            self.assertIn(name, read(path))

    def test_compose_variables_are_documented(self):
        for name in compose_env():
            self.assertIn(name, read(README), name)
        example = read(ROOT / ".env.example")
        for name in compose_env():
            if name.startswith("TEMPO_ASSISTANT") or name in {"TEMPO_UID", "TEMPO_GID", "TEMPO_MUSIC_DIR"}:
                self.assertIn(name, example, name)


class Routes(unittest.TestCase):
    def setUp(self):
        self.canonical, self.full = routes()
        text = read(README)
        self.header, self.rows = table_rows(text, "Method")
        self.table = {}
        for row in self.rows:
            method = row[0].strip("`")
            path = row[1].strip("`").split("?")[0]
            self.table[(method, path)] = row

    def test_the_extraction_finds_the_known_routes(self):
        for key in (("GET", "/health"), ("POST", "/login"), ("POST", "/scan"),
                    ("GET", "/api/v1/tracks/{id}/waveform"), ("POST", "/api/v1/assistant/chat"),
                    ("PUT", "/api/v1/artist-photos")):
            self.assertIn(key, self.canonical)
        self.assertGreaterEqual(len(self.canonical), 35)

    def test_table_has_method_endpoint_auth_and_description(self):
        self.assertEqual(self.header[:4], ["Method", "Endpoint", "Auth", "What"])

    def test_every_route_is_in_the_table(self):
        missing = sorted(set(self.canonical) - set(self.table))
        self.assertEqual(missing, [], "routes in the router but not in the README table")

    def test_table_names_no_route_that_does_not_exist(self):
        extra = sorted(set(self.table) - set(self.canonical))
        self.assertEqual(extra, [])

    def test_auth_column_matches_the_router(self):
        for key, auth in self.canonical.items():
            cell = self.table[key][2].lower()
            self.assertTrue(cell.startswith(auth), f"{key}: README says {cell!r}, router says {auth}")

    def test_every_row_has_a_description(self):
        for key, row in self.table.items():
            self.assertTrue(row[3], key)

    def test_prose_names_no_route_that_does_not_exist(self):
        method_path = re.compile(r"\b(GET|POST|PATCH|DELETE|PUT)\s+`?(/[A-Za-z0-9_/{}.\-]*)")
        for path in DOCS:
            text = read(path)
            for method, route in method_path.findall(text):
                route = route.rstrip(".")
                self.assertIn((method, route), self.full, f"{path.name}: {method} {route}")
            for route in re.findall(r"`(/api/v1[A-Za-z0-9_/{}.\-]*)", text):
                route = route.rstrip(".")
                self.assertTrue(
                    any(p == route for _, p in self.full) or route == "/api/v1",
                    f"{path.name}: {route}",
                )


class Links(unittest.TestCase):
    link = re.compile(r"(?<!\!)\[[^\]]*\]\(([^)\s]+)\)")

    def test_relative_links_and_anchors_resolve(self):
        for path in DOCS:
            for target in self.link.findall(strip_code_fences(read(path))):
                if re.match(r"[a-z]+:", target):
                    continue
                name, _, anchor = target.partition("#")
                dest = (path.parent / name).resolve() if name else path
                self.assertTrue(dest.exists(), f"{path.name}: {target} does not exist")
                if anchor:
                    self.assertTrue(dest.suffix == ".md", f"{path.name}: {target}")
                    self.assertIn(anchor, [slug(h) for h in headings(dest)], f"{path.name}: {target}")

    def test_images_exist(self):
        for path in DOCS:
            for target in re.findall(r'(?:src="|\]\()([^")\s]+\.(?:png|svg|jpg))', read(path)):
                if not re.match(r"[a-z]+:", target):
                    self.assertTrue((path.parent / target).exists(), f"{path.name}: {target}")

    def test_the_readme_links_every_docs_page(self):
        for page in (ROOT / "docs").glob("*.md"):
            self.assertIn(f"docs/{page.name}", read(README), page.name)


class Topics(unittest.TestCase):
    def setUp(self):
        self.text = read(README)
        self.docs = "\n".join(read(p) for p in DOCS)

    def has_heading(self, pattern):
        self.assertTrue(any(re.search(pattern, h, re.I) for h in headings(README)), pattern)

    def test_the_sections_the_task_asks_for_exist(self):
        for pattern in (r"setup code|first run|first start", r"connect", r"configuration", r"back ?up",
                        r"https", r"api", r"users|accounts", r"upgrad", r"assistant"):
            self.has_heading(pattern)

    def test_setup_covers_the_setup_code_and_signing_in_from_the_app(self):
        self.assertIn("Setup code", self.text)
        self.assertIn("docker compose logs tempo", self.text)
        self.assertIn("Create admin account", self.text)
        self.assertIn("Set up this server", self.text)

    def test_the_connect_step_names_the_screen_and_the_link(self):
        self.assertIn("Connect to server", self.text)
        self.assertIn("tempo://connect?url=", self.text)

    def test_backup_and_restore_cover_the_database_and_the_covers(self):
        for word in ("/data", "tempo.db", "tempo.db-wal", "cover"):
            self.assertIn(word, self.text)
        self.assertTrue(re.search(r"restore", self.text, re.I))

    def test_https_covers_tailscale_serve_and_a_reverse_proxy(self):
        for word in ("tailscale serve", "reverse proxy", "TEMPO_TRUSTED_PROXIES"):
            self.assertIn(word, self.text)

    def test_the_upgrade_note_names_the_new_app_id(self):
        gradle = read(ROOT / "frontend/android/app/build.gradle.kts")
        new_id = re.search(r'applicationId\s*=\s*"([^"]+)"', gradle).group(1)
        self.assertIn(new_id, self.text)
        self.assertIn("com.example.frontend", self.text)
        self.assertRegex(self.text, r"(?i)beside|next to|alongside")

    def test_the_assistant_section_covers_privacy_free_tier_and_switching_off(self):
        for word in ("What is sent", "free tier", "TEMPO_ASSISTANT_PROVIDER=off"):
            self.assertIn(word, self.text)

    def test_multi_user_notes_cover_roles_invites_and_rate_limits(self):
        for word in ("admin", "invite", "Retry-After", "TEMPO_TRUSTED_PROXIES"):
            self.assertIn(word, self.text)


class Honesty(unittest.TestCase):
    def test_nothing_is_promised_that_is_not_built(self):
        banned = re.compile(
            r"coming soon|not yet|so far|later release|will be added|planned|\bsoon\b|"
            r"no adapter yet|comes later|\bwill (?:be|get|have|let)\b",
            re.I,
        )
        for path in DOCS:
            for line in read(path).splitlines():
                self.assertIsNone(banned.search(line), f"{path.name}: {line[:80]}")

    def test_no_em_dashes_or_emoji(self):
        for path in DOCS:
            text = read(path)
            self.assertNotIn("—", text, path.name)
            self.assertIsNone(re.search("[\U0001F300-\U0001FAFF☀-➿]", text), path.name)

    def test_the_manifest_does_not_claim_the_server_makes_a_qr_code(self):
        manifest = read(ROOT / "frontend/android/app/src/main/AndroidManifest.xml")
        self.assertNotIn("what the server's QR code holds", manifest)

    def test_the_assistant_settings_comment_is_true(self):
        src = read(BACKEND / "internal/config/assistant.go")
        self.assertNotIn("the assistant itself comes later", src)


if __name__ == "__main__":
    unittest.main()
