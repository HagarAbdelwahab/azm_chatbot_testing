#!/usr/bin/env bash
# Log in to Agent Studio (email + password + emailed 6-digit code) and scope the
# session to one tenant. Prints ONE status line per call.
#
# Two calls, because the sign-in code arrives by email in between:
#
#   .claude/skills/test-chatbot-studio/login.sh [tenant]          # phase 1: email + password
#     -> "OTP REQUIRED since <UTC time>"   (exit 2; browser waits on the code screen)
#     -> or, if Studio skips the code, it goes straight on to the tenant step (exit 0)
#
#   printf '%s' "<code>" | .claude/skills/test-chatbot-studio/login.sh --otp [tenant]
#     -> phase 2: enters the code from stdin, verifies, then scopes the tenant
#
# Default tenant: Tarekat-Testing.
#
# Why a script: done by hand, every playwright-cli step prints the Playwright code it ran,
# and `fill` echoes the typed value, so the email AND PASSWORD land in the agent's
# context. Here all playwright-cli output goes to /dev/null, and the credentials come
# from .env, never from the command line. The code is read from stdin, not argv.
#
# Run from the repo root: playwright-cli keeps its session in ./.playwright-cli/, and
# phase 2 and run_tests.sh must run from the same directory.
set -uo pipefail

MODE=password
if [ "${1:-}" = "--otp" ]; then MODE=otp; shift; fi
TENANT="${1:-Tarekat-Testing}"
SESSION="${STUDIO_SESSION:-studio}"
[ -f .env ] && { set -a; . ./.env; set +a; }
: "${STUDIO_URL:?STUDIO_URL missing from .env}"

pc() { playwright-cli -s="$SESSION" "$@" >/dev/null 2>&1; }
ev() { playwright-cli -s="$SESSION" --raw eval "$1" 2>/dev/null | tail -1 | tr -d '"'; }

# Wait (up to N x 1s) until a JS predicate returns "1".
wait_for() {
  local js="$1" n="${2:-20}"
  for _ in $(seq 1 "$n"); do
    [ "$(ev "$js")" = "1" ] && return 0
    sleep 1
  done
  return 1
}

ON_DASH="() => location.pathname.startsWith('/dashboard') ? 1 : 0"
ON_CODE="() => document.querySelector('#login-code') ? 1 : 0"

scope_tenant() {
  # The account may have no tenant selected: until one is picked, agent pages are
  # blank and the API 404s on valid ids. The switcher renders "Loading…" at first.
  pc goto "$STUDIO_URL/dashboard/tenants"
  wait_for "() => [...document.querySelectorAll('button')].some(b => /select tenant|Tarekat|Insaf|test_tenant/.test(b.textContent) && !/Loading/.test(b.textContent)) ? 1 : 0" \
    || { echo "TENANT FAILED: tenant switcher never finished loading"; exit 1; }
  pc click "button:has-text('— select tenant —')"
  pc click "button:has-text('$TENANT')"
  local active
  active=$(ev "() => [...document.querySelectorAll('p')].find(p => /Active tenant/.test(p.textContent))?.nextElementSibling?.textContent.trim() || ''")
  if [ "$active" != "$TENANT" ]; then
    echo "TENANT FAILED: active tenant is '${active:-none}', wanted '$TENANT'"
    exit 1
  fi
  echo "studio   logged in · active tenant $TENANT · session '$SESSION'"
  exit 0
}

if [ "$MODE" = "password" ]; then
  : "${STUDIO_EMAIL:?STUDIO_EMAIL missing from .env}"
  : "${STUDIO_PASSWORD:?STUDIO_PASSWORD missing from .env}"
  pc open "$STUDIO_URL/login"
  wait_for "() => document.querySelector('input[type=password]') ? 1 : 0" \
    || { echo "LOGIN FAILED: login form not found at $STUDIO_URL/login"; exit 1; }
  pc fill "input[type=email], input[name=email]" "$STUDIO_EMAIL"
  pc fill "#login-password, input[type=password]" "$STUDIO_PASSWORD"
  # Record the time just before submitting: only a code email received after it is valid.
  SINCE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  pc click "button:has-text('Sign In')"
  wait_for "() => (document.querySelector('#login-code') || location.pathname.startsWith('/dashboard')) ? 1 : 0" \
    || { echo "LOGIN FAILED: neither the code screen nor /dashboard appeared (wrong email/password in .env, or the page changed)"; exit 1; }
  if [ "$(ev "$ON_CODE")" = "1" ]; then
    echo "OTP REQUIRED since $SINCE · fetch the newest 'Your Agent Studio sign-in code' email received after this time, then run: printf '%s' CODE | $0 --otp $TENANT"
    exit 2
  fi
  scope_tenant
fi

# --- MODE=otp ---------------------------------------------------------------
CODE=$(tr -dc '0-9' </dev/stdin)
[ "${#CODE}" -eq 6 ] || { echo "OTP FAILED: expected 6 digits on stdin, got ${#CODE}"; exit 1; }
[ "$(ev "$ON_CODE")" = "1" ] \
  || { echo "OTP FAILED: the code screen is not open in session '$SESSION' (run phase 1 again from this directory)"; exit 1; }
pc fill "#login-code" "$CODE"
pc click "button[type=submit]"
if ! wait_for "$ON_DASH" 15; then
  err=$(ev "() => (document.querySelector('[role=alert]')?.textContent || '').trim()")
  echo "OTP FAILED: did not reach /dashboard${err:+ · page says: $err} (wrong, used or expired code: run phase 1 again for a new one)"
  exit 1
fi
scope_tenant
