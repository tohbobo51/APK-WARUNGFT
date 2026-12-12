#!/usr/bin/env python3
"""Check conversation RLS using two dedicated test-user access tokens.

Required environment variables:
  WARUNGFT_SUPABASE_URL, WARUNGFT_SUPABASE_ANON_KEY,
  WARUNGFT_TEST_OWNER_TOKEN, WARUNGFT_TEST_OUTSIDER_TOKEN,
  WARUNGFT_TEST_CONVERSATION_ID (a conversation owned by the first test user).

This script performs read-only REST requests. The owner must see the target
conversation; the unrelated authenticated user must receive an empty result.
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request


def required(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        raise SystemExit(f"Missing required environment variable: {name}")
    return value


base = required("WARUNGFT_SUPABASE_URL").rstrip("/")
key = required("WARUNGFT_SUPABASE_ANON_KEY")
owner = required("WARUNGFT_TEST_OWNER_TOKEN")
outsider = required("WARUNGFT_TEST_OUTSIDER_TOKEN")
conversation_id = required("WARUNGFT_TEST_CONVERSATION_ID")
query = urllib.parse.urlencode({"select": "id", "id": f"eq.{conversation_id}"})
url = f"{base}/rest/v1/direct_conversations?{query}"


def visible_count(token: str) -> int:
    request = urllib.request.Request(url, headers={
        "apikey": key,
        "Authorization": f"Bearer {token}",
        "Accept": "application/json",
    })
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            if response.status != 200:
                raise RuntimeError(f"unexpected HTTP status {response.status}")
            rows = json.loads(response.read().decode("utf-8"))
            if not isinstance(rows, list):
                raise RuntimeError("REST response was not a JSON list")
            return len(rows)
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"REST request failed with HTTP {error.code}") from error


try:
    owner_count = visible_count(owner)
    outsider_count = visible_count(outsider)
except Exception as error:
    print(f"RLS test could not complete: {error}", file=sys.stderr)
    raise SystemExit(2)

if owner_count != 1:
    raise SystemExit(f"FAIL: owner expected 1 visible conversation, got {owner_count}")
if outsider_count != 0:
    raise SystemExit(f"FAIL: unrelated user expected 0 visible conversations, got {outsider_count}")
print("PASS: owner can read the conversation; unrelated authenticated user cannot.")
