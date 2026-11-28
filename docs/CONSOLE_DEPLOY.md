# Demo console — DNS, AWS, local run, push, deploy

End-to-end procedure, in the order to actually run it.

---

## First: no new subdomains are needed

This is worth settling before anything else, because it changes how much work
this is.

| Hostname | Already exists | Needed by the console |
|---|---|---|
| `www.payroll-credit.com` | Yes — shares the apex's site block today | **Yes — this is the canonical address.** Landing page, console and `/api/*` all live here |
| `ingestion.payroll-credit.com` | Yes | No — untouched |
| `income.payroll-credit.com` | Yes | No — untouched |
| `decision.payroll-credit.com` | Yes | No — untouched |
| `creditprofile.payroll-credit.com` | Yes | No — untouched |
| `payroll-credit.com` | Yes — serves the plain-text service index today | Becomes a redirect to `www`, preserving the path |

The console lives at `www.payroll-credit.com/console/` and calls
`www.payroll-credit.com/api/...`. Both are paths on a hostname you already have,
with a certificate you already hold. That is the entire reason the design routes
through the apex instead of giving the console its own address: a page on
`console.payroll-credit.com` calling `ingestion.payroll-credit.com` is a
cross-origin request, and would need CORS headers added to four services in two
languages. A path on the same host needs none.

So phase 1 is **verification**, not creation. The only open question is `www`,
and the appendix covers it.

> I could not check any of this for you. The environment I am working in blocks
> outbound connections to hosts outside its allowlist, so every command in
> phase 1 is one for you to run.

---

## What this adds

| Path | Serves |
|---|---|
| `https://www.payroll-credit.com/` | Landing page, replacing the current plain-text index |
| `https://www.payroll-credit.com/console/` | Live API console |
| `https://www.payroll-credit.com/api/*` | Same-origin proxy to the four services |
| `https://www.payroll-credit.com/status/*` | Health proxies for the landing page's status panel |
| `https://payroll-credit.com/*` | 301 redirect to the same path on `www` |

Files touched:

| File | New or changed |
|---|---|
| `infra/Caddyfile` | Changed — apex becomes a redirect, `www` gains a document root and eight routes. Phase 2 captures the running version first |
| `infra/Caddyfile.live` | New — the config as it ran before this change, kept as the rollback reference |
| `infra/Caddyfile.local` | New — local development only |
| `infra/site/index.html` | New — landing page |
| `infra/site/console/index.html` | New — the console |
| `docker-compose.yml` | Changed — two mount lines added to the `caddy` service |
| `docker-compose.local.yml` | New — local overlay |
| `scripts/verify-console.sh` | New — end-to-end check |
| `docs/CONSOLE_DEPLOY.md` | New — this file |

**Not touched:** no service code, no database schema, no Kafka topic, no new
container, no new published port, no new DNS record, no new certificate. Every
`curl` example in `docs/DEMO.md` keeps working unchanged.

---

## Why the `/api/*` routes exist

`handle_path` strips the matched prefix before the rewrite runs, so `{path}` is
whatever followed it. I verified each of these against a running Caddy with echo
servers standing in for the four services:

| Browser requests | Arrives at the service as |
|---|---|
| `POST /api/events` | `ingestion-service:8081` `POST /v1/payroll/events` |
| `GET /api/income/u-1` | `income-verification-service:8082` `GET /v1/income/verification/u-1` |
| `GET /api/decision/u-1` | `decision-service:8083` `GET /v1/eligibility/u-1` |
| `GET /api/profile/u-1` | `credit-profile-service:8084` `GET /v1/credit-profile/u-1` |
| `GET /status/ingestion` | `ingestion-service:8081` `GET /v1/payroll/health` |

---

# Phase 0 · Make SSH work without `-i`

Every `ssh` and `scp` command below is written as plain
`ubuntu@3.229.114.98`. If you normally connect with
`ssh -i ~/Downloads/payroll-credit-key.pem ubuntu@3.229.114.98`, they will all
fail with `Permission denied (publickey)` — `scp` does not inherit the key from
your `ssh` habit, and there is no reason to remember a flag a config file can
hold.

Teach SSH the key once:

```bash
mkdir -p ~/.ssh
cat >> ~/.ssh/config <<'EOF'

Host 3.229.114.98
    User ubuntu
    IdentityFile ~/Downloads/payroll-credit-key.pem
EOF
```

Keying the entry on the IP rather than a nickname means every command in this
document works exactly as printed, with no flag and no substitution.

Test it:

```bash
ssh ubuntu@3.229.114.98 'echo connected; hostname'
```

If that prints `connected`, you are done with this phase.

**While you are here**, consider moving the key out of `~/Downloads`. That
folder is the one people empty without looking, and losing this file means
losing access to the instance:

```bash
mv ~/Downloads/payroll-credit-key.pem ~/.ssh/
chmod 600 ~/.ssh/payroll-credit-key.pem
```

If you move it, change `IdentityFile` in the config to
`~/.ssh/payroll-credit-key.pem` to match.

---

# Phase 1 · Verify DNS and AWS

Nothing here should need changing. Run it anyway: if one of these is not true,
you find out now instead of from a browser that will not load.

### 1.1 · The apex points at the Elastic IP

```bash
nslookup payroll-credit.com
```

Expect `3.229.114.98`. Works on macOS, Linux and Windows.

If it returns something else, your DNS still points at the old address and the
apex you see today is being served by something other than this VM. Fix that
before going further.

### 1.2 · Who holds the DNS

```bash
nslookup -type=NS payroll-credit.com
```

If the answer contains `awsdns`, your zone is in **Route 53** and you edit
records in the AWS console. Anything else means your **registrar** holds the
zone and you edit records there. Note which, because 1.4 may need it.

### 1.3 · Ports 80 and 443 are open to the world

In the AWS console: **EC2 → Instances →** select the instance **→ Security**
tab **→** click the security group **→ Inbound rules**.

Two rules must be present:

| Type | Port | Source |
|---|---|---|
| HTTP | 80 | `0.0.0.0/0` |
| HTTPS | 443 | `0.0.0.0/0` |

Both are almost certainly there already, since the four subdomains serve HTTPS
publicly today. Check anyway for one reason: **port 80 must be reachable from
anywhere for Caddy to renew certificates.** Caddy answers the ACME HTTP-01
challenge on port 80. If someone narrowed that rule to your own IP at some
point, renewals fail silently until a certificate expires and the whole site
goes down at once.

Leave the database ports as they are — restricted to your own IP, which is
correct.

### 1.4 · `www` — already settled, but note the change

The capture in phase 2 showed the live config serves `www` from the apex's own
site block:

```
payroll-credit.com, www.payroll-credit.com {
	respond "..." 200
}
```

Caddy could not serve that block without a certificate for `www`, and could not
hold a certificate for `www` without the DNS record existing. So **the record
exists, the certificate exists, and there is nothing to create.** Confirm in one
command if you want it in writing:

```bash
nslookup www.payroll-credit.com
```

**What does change.** Today both names serve the same plain text from one
block. The replacement makes `www` the canonical address and turns the bare
apex into a redirect:

```
www.payroll-credit.com {
	root * /srv/site
	...   # the /status/* and /api/* routes, and file_server
}

payroll-credit.com {
	redir https://www.payroll-credit.com{uri} permanent
}
```

`{uri}` carries the path across, so an old link to
`payroll-credit.com/console/` still arrives at
`www.payroll-credit.com/console/`. Nothing 404s.

**The routes must stay in the same block that serves the pages.** This is the
part worth understanding rather than copying. The console is served from `www`,
so it calls `www.payroll-credit.com/api/...`. If the `/api/*` routes were left
on the bare apex, every call would be cross-origin again and the browser would
block it — which is the exact problem this whole design exists to avoid. The
pages and the routes travel together.

No ACME work happens either way. Caddy already holds certificates for both
names in `caddy_data`, and swapping which one redirects does not change the set
of names needing one.

### 1.5 · The VM is actually up

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://www.payroll-credit.com/
curl -s https://ingestion.payroll-credit.com/v1/payroll/health
```

If these do not answer, stop and sort that out first — the instance may be
stopped, or the AWS credits may have run out. Deploying onto a VM that is not
serving will only confuse the diagnosis later.

---

# Phase 2 · Capture what is actually running

The landing page was never deployed and these files were never in git. That
means the Caddyfile serving `payroll-credit.com` right now exists in exactly one
place — the VM — and nothing in the repository describes it.

It also means the replacement in this package was written from your *description*
of the setup, not from the file itself. Anything you added by hand on the VM is
not in it.

So this phase is the one that protects you: bring the live file into the
repository, then read the difference before replacing it. Do not skip to phase 3.

### 2.1 · Find the file Caddy is really using

```bash
ssh ubuntu@3.229.114.98 "cd ~/payroll-credit-mvp && \
  docker compose config | sed -n '/^  caddy:/,/^  [a-z-]*:\$/p'"
```

In the `volumes:` entries, one ends in `/etc/caddy/Caddyfile`. The left-hand
side is where the live file lives — it may be inside the repository, beside it,
or somewhere else entirely.

### 2.2 · Copy it down to your laptop and commit it

Read it out of the running container rather than off the disk. That is the file
Caddy is certainly using, whatever the mount says.

**Do it in two steps.** A single `ssh ... > file` one-liner works on macOS and
Linux, but on Windows under Git Bash it has two ways to fail: the redirect is
set up before the command runs, so it fails silently if the target directory
does not exist yet, and MSYS may rewrite the `/etc/caddy/Caddyfile` argument
into a Windows path before `ssh` ever sees it. Two steps avoid both.

First, write the file on the VM and look at it there:

```bash
ssh ubuntu@3.229.114.98
cd ~/payroll-credit-mvp
docker compose exec -T caddy cat /etc/caddy/Caddyfile > /tmp/Caddyfile.live
wc -l /tmp/Caddyfile.live
head -30 /tmp/Caddyfile.live
exit
```

`-T` matters: without it `docker compose exec` allocates a TTY and corrupts the
redirected output with control characters. If `wc -l` reports 0, Caddy is not
reading that path — go back to 2.1 and check the mount.

Then bring it down with `scp`, which takes the remote path as its own argument
and is not subject to the quoting problem:

```bash
cd /path/to/your/payroll-credit-mvp     # your local clone, not your home folder
mkdir -p infra
scp ubuntu@3.229.114.98:/tmp/Caddyfile.live infra/Caddyfile.live
```

If you are not sure where the clone is on this machine:

```bash
ls -d ~/payroll-credit-mvp 2>/dev/null \
  || find /c/Users -maxdepth 4 -type d -name payroll-credit-mvp 2>/dev/null | head
```

If nothing turns up, you have no local clone yet and phase 5 cannot run. Clone
it first:

```bash
cd ~
git clone https://github.com/claytonmota/payroll-credit-mvp.git
cd payroll-credit-mvp
```

Check it arrived intact, then commit it on its own, before any other change:

```bash
head -20 infra/Caddyfile.live
wc -l infra/Caddyfile.live

git add infra/Caddyfile.live
git commit -m "chore(caddy): capture the Caddyfile currently serving production

Recorded exactly as it runs today. This file had only ever existed on the VM,
so there was no version of it anywhere else."
```

Now there is a commit that reproduces today's production, independent of
anything that follows. That is worth having regardless of how the rest goes.

### 2.3 · Read the difference before you accept the replacement

Unpack the archive first — this is the step phase 3 repeats, and doing it now
costs nothing:

```bash
unzip -o ~/Downloads/console-deploy-v4.zip -d /tmp/console-pkg
ls /tmp/console-pkg/console-deploy/infra/
```

You should see `Caddyfile`, `Caddyfile.local` and `site`. If `unzip` is not
available in Git Bash, extract the archive with Windows Explorer into a folder
and point the paths below at it instead.

```bash
diff -u infra/Caddyfile.live /tmp/console-pkg/console-deploy/infra/Caddyfile
```

Read every line of that output. What you should see:

- the apex block changing from a `respond` to a document root plus the
  `/status/*` and `/api/*` routes;
- `www` moving out of the apex's site-block header into its own redirect block;
- the four subdomain blocks identical on both sides.

**What this capture actually found, on 28 Nov 2026.** The live file was 23
lines and held nothing beyond the above: the global `email
claytons.mota@gmail.com`, one apex block serving `payroll-credit.com,
www.payroll-credit.com` with a plain-text `respond`, and four
`reverse_proxy` blocks. No `log`, no custom `header`, no `tls`, no
`basic_auth`, no rate limiting — nothing that needed carrying forward, and the
ACME email in the replacement already matches. If your diff shows more than
this, something was added since, and it needs reading before you go on.

What you are hunting for is anything **in the live file but not in the
replacement** that you want to keep: a `log` directive, custom headers, a rate
limit, `basic_auth`, a `tls` block, a different ACME email address, an
`encode` setting, a `header` for CORS someone added by hand.

If you find something, copy it into `infra/Caddyfile` before going on — and into
`infra/Caddyfile.local` too if it affects routing rather than TLS, so the local
run keeps testing the same thing you deploy.

If the diff shows the four subdomain blocks differing in any way, stop and look
closely. Those are serving today and this change is not supposed to touch them.

### 2.4 · Check the repository's own state

```bash
cd ~/Documents/projeto_payroll/payroll-credit-mvp
git status --porcelain
git ls-files infra/
docker compose config | sed -n '/^  caddy:/,/^  [a-z-]*:$/p'
```

The mount to note is this one:

```
source: .../payroll-credit-mvp/infra/Caddyfile
target: /etc/caddy/Caddyfile
```

A single-file bind from `infra/`. Phase 4 keeps it and adds two lines beside it.

### 2.5 · Has the VM drifted from the repository?

This is the check the capture actually earns you. If `git ls-files infra/`
listed `infra/Caddyfile`, then a version of this file is tracked — and the VM
may or may not still match it. Somebody editing the live file directly, months
ago, would leave no trace anywhere except this comparison:

```bash
diff -u infra/Caddyfile infra/Caddyfile.live
```

**No output** means the repository and the running config agree. Good: the
tracked file is trustworthy, and phase 3 edits a file that genuinely represents
production.

**Any output** means the VM was edited by hand at some point and the repository
has been lying ever since. Read the difference carefully before going further —
whatever is only in `Caddyfile.live` is running in production today, and
deploying from the repository would silently remove it.

If `git ls-files infra/` listed nothing, the file was never tracked, the commit
you made in 2.2 is its first appearance in git, and there is nothing to compare
against.

---

# Phase 3 · Put the files in place

Unpack the archive somewhere outside the repository, then copy its contents in.
The archive mirrors the repository layout, so nothing needs renaming.

**The backup already exists.** Phase 2.2 committed `infra/Caddyfile.live`, which
is today's production config recorded exactly as it runs. Keep that file in the
repository permanently — it is the only record of what the apex looked like
before this change.

macOS or Linux:

```bash
unzip -o ~/Downloads/console-deploy-v4.zip -d /tmp/console-pkg
cp -R /tmp/console-pkg/console-deploy/. ~/payroll-credit-mvp/
```

Windows: open the archive and drag `caddy`, `docs`, `scripts` and
`docker-compose.local.yml` into the repository folder, allowing the merge.

If the old Caddyfile was at the repository root, remove it now so there is one
source of truth:

```bash
git rm --cached Caddyfile 2>/dev/null; rm -f Caddyfile
```

Check the result:

```bash
find infra docs scripts -type f | sort
```

Expected:

```
infra/Caddyfile
infra/Caddyfile.live
infra/Caddyfile.local
infra/site/console/index.html
infra/site/index.html
docs/CONSOLE_DEPLOY.md
scripts/verify-console.sh
```

Two things to apply now, if they apply to you:

- If you decided in 1.4 that `www` should keep serving content rather than
  redirecting, merge the two blocks back into one.
- If the diff in 2.3 turned up a directive worth keeping, copy it in now.

Then run the diff one more time, against the file as it will actually deploy:

```bash
diff -u infra/Caddyfile.live infra/Caddyfile
```

Everything in that output should be a change you can name out loud.

---

# Phase 4 · Adjust the `caddy` service

Your `caddy` service already mounts the Caddyfile as a single file:

```yaml
      - ./infra/Caddyfile:/etc/caddy/Caddyfile
```

Keep that line. Two more are needed beside it — one so the container can also
see `Caddyfile.local`, one so it can serve the pages. Everything else about the
service stays exactly as it is:

```yaml
  caddy:
    # image, restart, ports, depends_on, networks — all unchanged
    volumes:
      - ./infra/Caddyfile:/etc/caddy/Caddyfile:ro
      - ./infra/Caddyfile.local:/etc/caddy/Caddyfile.local:ro    # add
      - ./infra/site:/srv/site:ro                                # add
      - caddy_data:/data
      - caddy_config:/config
```

Mounting the two files individually rather than binding the whole `infra/`
directory onto `/etc/caddy` is deliberate: `infra/` may hold other things that
have no business being readable inside the web-facing container, and this keeps
the change to your compose file down to two added lines.

The `:ro` on the first line is new and optional. A config file has no reason to
be writable from inside the container.

**Do not add a `command:` here.** The `caddy:2-alpine` image already runs
`caddy run --config /etc/caddy/Caddyfile`, which is the production file. The
local overlay overrides `command` to point at `Caddyfile.local` instead —
`command` is a single value, so the override replaces it outright and there is
no Compose merge behaviour to reason about.

**Confirm `caddy_data` and `caddy_config` are declared** at the bottom of the
file. They hold your TLS certificates; losing them means re-issuing from
Let's Encrypt, which is rate-limited.

```yaml
volumes:
  caddy_data:
  caddy_config:
```

While you are in the file, the obsolete `version:` line at the top can go. It is
what prints `the attribute 'version' is obsolete` on every command.

---

# Phase 5 · Run everything locally

The local overlay switches Caddy to `Caddyfile.local`, which serves on plain
HTTP with automatic HTTPS off. Without it, Caddy would try to obtain a
certificate for `www.payroll-credit.com` from a laptop that does not own that
address.

```bash
cd ~/payroll-credit-mvp
docker compose -f docker-compose.yml -f docker-compose.local.yml up -d
```

Kafka, PostgreSQL, MongoDB and four services need roughly 60 to 90 seconds
before the pipeline answers. Watch until everything is up:

```bash
docker compose ps
```

### If port 80 is already taken

```bash
lsof -i :80                        # macOS / Linux
netstat -ano | findstr :80         # Windows
```

Stop whatever holds it, or change the mapping in `docker-compose.yml` to
`"8080:80"` for the local run and use `http://localhost:8080` below. Adding a
second mapping in the overlay will not work: Compose concatenates `ports` rather
than replacing them, so both would be published and port 80 would still clash.

### Verify

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://localhost/
curl -s -o /dev/null -w '%{http_code}\n' http://localhost/console/
# both: 200

BASE=http://localhost bash scripts/verify-console.sh
```

The script submits four pay events for a throwaway `-thinfile` worker, polls the
three read endpoints, prints the stored `reasoning`, and exits non-zero if
anything fails.

Then open `http://localhost/console/`, pick **Thin file — no bureau record**,
and press **Run scenario**. Section 4 of the page lists every HTTP call it made
with status codes — if something is wrong, that table names the call.

### Stop the local stack

```bash
docker compose -f docker-compose.yml -f docker-compose.local.yml down
```

Leave off `-v`. With it you would delete the volumes, including the local
databases.

---

# Phase 6 · Commit and push

```bash
cd ~/payroll-credit-mvp
git checkout -b feat/demo-console

git add infra docs/CONSOLE_DEPLOY.md scripts/verify-console.sh \
        docker-compose.yml docker-compose.local.yml
```

**Record the executable bit through git, not with `chmod` on the VM.** This is
the exact thing that silently broke the pull before: a `chmod +x` run on the VM
created a mode-only local change, which blocked the fast-forward and left the VM
seven commits behind with no error that said so.

```bash
git update-index --chmod=+x scripts/verify-console.sh
```

`infra/Caddyfile.live` is already committed from phase 2.2 and stays in the
repository — it is the record of what production looked like before this. The
dated `.bak` copies made on the VM are different: those are scratch, and should
never be committed.

```bash
git status --short
# nothing matching Caddyfile.bak.* should appear. If it does:
echo 'Caddyfile.bak*' >> .gitignore
git reset Caddyfile.bak.*
```

Commit, fast-forward `main`, push:

```bash
git commit -m "feat(console): add browser demo console and same-origin /api proxy

Serve the apex from infra/site and add four same-origin proxy routes so a
browser page can exercise the four services without CORS headers on any of
them. Adds a local-only Caddyfile and Compose overlay for testing, plus a
verification script for the deployed routes.

Service subdomains, service code, database schemas and Kafka topics are
unchanged."

git checkout main
git merge --ff-only feat/demo-console
git push origin main
```

Confirm the mode landed, since this is the step that has gone wrong before:

```bash
git ls-files -s scripts/verify-console.sh
# expect mode 100755, not 100644
```

---

# Phase 7 · Deploy on the VM

```bash
ssh ubuntu@3.229.114.98
cd ~/payroll-credit-mvp
```

### 7.1 · Clean tree, or the pull will not fast-forward

```bash
git status --porcelain
```

If anything is listed, look before discarding:

```bash
git diff
git stash            # or: git checkout -- .
```

### 7.2 · Back up the live Caddyfile

```bash
cp infra/Caddyfile "Caddyfile.bak.$(date +%F)" 2>/dev/null \
  || cp Caddyfile "Caddyfile.bak.$(date +%F)"
```

### 7.3 · Pull

```bash
git pull --ff-only origin main
git log --oneline -1
```

`--ff-only` is deliberate: if the VM has diverged, it refuses loudly instead of
opening a merge you did not expect.

### 7.4 · Validate before touching the running stack

```bash
docker run --rm -v "$PWD/infra:/etc/caddy:ro" caddy:2-alpine \
  caddy validate --config /etc/caddy/Caddyfile
```

A throwaway container, so the live Caddy keeps serving whatever happens here.
Expect `Valid configuration`. If it reports a parse error, fix it before going
on — nothing has changed yet.

### 7.5 · Recreate the container

The mounts changed, so a reload is not enough. The container has to be recreated:

```bash
docker compose up -d caddy
docker compose logs --tail=40 caddy
```

Expect no certificate activity in the logs at all. The apex, `www` and the four
subdomains all already hold certificates in `caddy_data`, and splitting `www`
into its own block does not change which names need one. If you *do* see ACME
errors, something about the hostnames changed — stop and read the diff again.

Confirm both Caddyfiles and the site are visible inside:

```bash
docker compose exec caddy ls /etc/caddy /srv/site /srv/site/console
```

### 7.6 · Verify

```bash
bash scripts/verify-console.sh
```

It defaults to `https://www.payroll-credit.com`, the canonical host.

Check the apex redirect carries the path across:

```bash
curl -s -o /dev/null -w '%{http_code} -> %{redirect_url}\n' \
  https://payroll-credit.com/console/
# expect: 301 -> https://www.payroll-credit.com/console/
```

Then open `https://www.payroll-credit.com/console/` in a browser and run the
thin-file scenario. Check the four subdomains still answer:

```bash
for h in ingestion income decision creditprofile; do
  printf '%-16s %s\n' "$h" \
    "$(curl -s -o /dev/null -w '%{http_code}' https://$h.payroll-credit.com/v1/)"
done
```

Any status other than `000` means the host is reachable; the exact code depends
on the path.

---

# Rollback

Nothing here changes a service, a schema, a topic or a DNS record, so rollback
is only Caddy and three static files.

```bash
cd ~/payroll-credit-mvp
git log --oneline -3
git revert --no-edit <the console commit>
docker compose up -d caddy
```

Or, without touching history:

```bash
git checkout <previous-sha> -- infra/ docker-compose.yml
docker compose up -d caddy
```

Or from the backup alone, if the repository is in a confusing state:

```bash
cp Caddyfile.bak.YYYY-MM-DD infra/Caddyfile
docker compose up -d caddy
```

The service subdomains are defined in their own site blocks and are not affected
by anything inside the apex block, so a mistake in the new routes cannot break
`ingestion.payroll-credit.com` and the other three.

---

# Troubleshooting

| What you see | What it means |
|---|---|
| Every page 404s, subdomains fine | `/srv/site` is not mounted or is empty. `docker compose exec caddy ls /srv/site` |
| `/` works, `/console/` 404s | `infra/site/console/index.html` did not get copied. Same `ls` |
| Caddy container restarting | Bad Caddyfile. `docker compose logs caddy` names the line |
| Console says "the browser could not reach the API" | An `/api/*` route is wrong, or Caddy is running the other Caddyfile. `docker compose exec caddy ls /etc/caddy` |
| `POST /api/events` returns 404 | That route is `handle`, not `handle_path` — `handle_path` would strip the prefix and leave nothing to rewrite |
| Console reaches "no result within 30 s" | Not a routing problem. A consumer is lagging or a service is down: `docker compose ps`, then that service's logs |
| Repeated ACME or `obtain certificate` errors in the logs | A hostname in the new config is one Caddy has no certificate for. Compare the site-block headers on both sides of the diff |
| Something that used to work on the apex no longer does | A directive from the old config was dropped. `diff -u infra/Caddyfile.live infra/Caddyfile` and look for what is on the left but not the right |
| Certificate errors locally | The overlay was not passed. Both `-f` flags are required, in that order |
| `git pull` refuses to fast-forward | Usually a mode-only diff from a `chmod` on the VM. `git diff` to confirm, then `git checkout -- .` |
| `the attribute 'version' is obsolete` | Harmless. Delete the `version:` line from `docker-compose.yml` |

---

# Appendix · If you would rather have `console.payroll-credit.com`

You can, but it costs more than it gives, and here is the honest trade.

A page served from `console.payroll-credit.com` calling
`www.payroll-credit.com/api/...` is a cross-origin request again, so that site
block would need its own copy of the four `/api/*` routes:

```
console.payroll-credit.com {
	root * /srv/site/console
	encode gzip

	handle /api/events {
		rewrite * /v1/payroll/events
		reverse_proxy ingestion-service:8081
	}
	# ... and the other three, duplicated from the www block ...

	handle {
		file_server
	}
}
```

That means a new DNS record, a new certificate, and the same four routes
maintained in two places where they can drift apart. What you get is a slightly
shorter address.

The path version also has one advantage that matters for outreach: a credit
union that opens `www.payroll-credit.com/console/` and presses the back button
lands on the page explaining what the system is. A standalone subdomain drops
them nowhere.

My recommendation is to keep the path. If you do want the subdomain later, it is
an additive change — add the block, add the record, and the path keeps working.

---

# What this is, and what it is not

The console is an outreach instrument: something to put in front of a credit
union so that a non-engineer can watch the system work in ninety seconds, and so
that the stored reason behind a decision is the first thing they see rather than
a detail buried in a specification.

It is not evidence of adoption. A prototype with a front end is still a
prototype, and nothing here changes that. What changes it is an institution
running the thing against its own question — which is what the console exists to
make easy to say yes to.
