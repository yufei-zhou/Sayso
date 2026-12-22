"""Run the eval set against OpenAI or Claude models with streaming, recording latency and output.

Usage: python3 eval/run.py --models gpt-5.6-luna gpt-5.6-terra --tag v1 [--only p01,r02] [--effort none]
Claude models take their settings in the name: claude-haiku-5-5@low:disabled = effort low, thinking disabled
(omit ":…" to leave thinking at the model's default).
Writes eval/results/<tag>.jsonl (one line per model x item x task).
Keys: SAYSO_EVAL_KEY (OpenAI; else the Keychain, service "Sayso", account "openai") and SAYSO_CLAUDE_KEY (Claude).
"""
import argparse, json, os, re, subprocess, sys, time, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# SAYSO_EVAL_LANG=fr: French prompts (prompts/fr), French items (eval/fr/items.json), results in eval/results/fr.
LANG = os.environ.get("SAYSO_EVAL_LANG", "en")
PROMPTS = os.environ.get("SAYSO_PROMPTS", os.path.join(ROOT, "prompts", *([LANG] if LANG != "en" else [])))
RESULTS = os.path.join(ROOT, "eval", "results", *([LANG] if LANG != "en" else []))


def read(name):
    with open(os.path.join(PROMPTS, name), encoding="utf-8") as f:
        return f.read().strip()


def build_prompt(mode, style, claude=False):
    """Compose task + voice + format (+ the Claude-only line, as in the app); keep only lines tagged for this style."""
    if style is None:
        return read("grammar.md")
    lines = []
    for line in read(f"{mode}.md").splitlines():
        m = re.match(r"\[(sharp|chill)\] ?(.*)", line)
        if m:
            if m.group(1) == style:
                lines.append(m.group(2))
        else:
            lines.append(line)
    prompt = "\n".join(lines) + "\n\n" + read(f"_{style}.md") + "\n\n" + read("_format.md")
    if claude:
        with open(os.path.join(ROOT, "prompts", "_claude.md"), encoding="utf-8") as f:
            prompt += "\n\n" + f.read().strip()
    return prompt


def build_input(mode, style, text):
    """Few-shot examples as prior turns, then the real input."""
    if style is None:
        return text
    path = os.path.join(PROMPTS, "examples.json")  # optional; the app no longer uses examples (round 6)
    ex = json.load(open(path, encoding="utf-8")).get(f"{mode}_{style}", []) if os.path.exists(path) else []
    msgs = []
    for i, o in ex:
        msgs += [{"role": "user", "content": i}, {"role": "assistant", "content": o}]
    return msgs + [{"role": "user", "content": text}]


def user_turn(mode, item):
    """Same shape the app sends: reply mode labels the message and the optional note."""
    if mode != "reply":
        return item["text"]
    note = item.get("note", "")
    return "Message:\n" + item["text"] + (f"\n\nMy note: {note}" if note else "")


def tasks_for(mode):
    out = [(mode, "sharp"), (mode, "chill")]
    if mode == "polish":
        out.append((mode, None))
    return out


def api_key():
    if os.environ.get("SAYSO_EVAL_KEY"):  # read once by the caller, so several runs ask the Keychain only once
        return os.environ["SAYSO_EVAL_KEY"]
    return subprocess.run(["security", "find-generic-password", "-s", "Sayso", "-a", "openai", "-w"],
                          capture_output=True, text=True, check=True).stdout.strip()


MIN_EFFORT = {"gpt-6.2-sol": "low", "gpt-6.1-sol": "low", "gpt-6.1-terra": "low"}  # these reject 'none'


def stream_claude(key, spec, system, user):
    """Claude Messages API; same record shape as stream(). Waits and retries when the account's concurrency or rate
    limit is hit (429/529), timing only the attempt that went through."""
    for attempt in range(6):
        res = stream_claude_once(key, spec, system, user)
        err = res.get("error", "")
        if not (err.startswith("HTTP 429") or err.startswith("HTTP 529") or "overloaded_error" in err):
            return res
        time.sleep(min(2 ** attempt, 20))
    return res


def stream_claude_once(key, spec, system, user):
    model, _, settings = spec.partition("@")
    effort, _, thinking = settings.partition(":")
    msgs = user if isinstance(user, list) else [{"role": "user", "content": user}]
    body = {"model": model, "max_tokens": 4096, "system": system, "messages": msgs, "stream": True}
    if effort:
        body["output_config"] = {"effort": effort}
    if thinking:
        body["thinking"] = {"type": thinking}
    headers = {"x-api-key": key, "anthropic-version": "2023-06-01", "content-type": "application/json"}
    if model.startswith(("claude-opus", "claude-sonnet")):
        body["fallbacks"] = "default"
        headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
    req = urllib.request.Request("https://api.anthropic.com/v1/messages", data=json.dumps(body).encode(), headers=headers)
    t0 = time.monotonic()
    ttft, text, usage, stop = None, [], {}, None
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            for raw in r:
                line = raw.decode().strip()
                if not line.startswith("data:"):
                    continue
                ev = json.loads(line[5:])
                t = ev.get("type")
                if t == "content_block_delta" and ev["delta"].get("type") == "text_delta":
                    if ttft is None:
                        ttft = time.monotonic() - t0
                    text.append(ev["delta"]["text"])
                elif t == "message_start":
                    usage.update(ev["message"].get("usage") or {})
                elif t == "message_delta":
                    usage.update(ev.get("usage") or {})
                    stop = ev["delta"].get("stop_reason") or stop
                elif t == "error":
                    return {"error": json.dumps(ev)[:500]}
    except urllib.error.HTTPError as e:
        return {"error": f"HTTP {e.code}: {e.read().decode()[:500]}"}
    except Exception as e:  # network, timeout
        return {"error": repr(e)}
    return {"ttft": ttft, "total": time.monotonic() - t0, "text": "".join(text), "usage": usage, "stop": stop}


def stream(key, model, system, user, effort):
    body = {"model": model, "instructions": system, "input": user, "stream": True, "store": False}
    if effort:
        if effort == "none" and model in MIN_EFFORT:
            effort = MIN_EFFORT[model]
        body["reasoning"] = {"effort": effort}
    req = urllib.request.Request("https://api.openai.com/v1/responses", data=json.dumps(body).encode(),
                                 headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"})
    t0 = time.monotonic()
    ttft, text, usage = None, [], None
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            for raw in r:
                line = raw.decode().strip()
                if not line.startswith("data:"):
                    continue
                ev = json.loads(line[5:])
                if ev.get("type") == "response.output_text.delta":
                    if ttft is None:
                        ttft = time.monotonic() - t0
                    text.append(ev["delta"])
                elif ev.get("type") == "response.completed":
                    usage = ev["response"].get("usage")
                elif ev.get("type") in ("error", "response.failed"):
                    return {"error": json.dumps(ev)[:500]}
    except urllib.error.HTTPError as e:
        return {"error": f"HTTP {e.code}: {e.read().decode()[:500]}"}
    except Exception as e:  # network, timeout
        return {"error": repr(e)}
    return {"ttft": ttft, "total": time.monotonic() - t0, "text": "".join(text), "usage": usage}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", nargs="+", required=True)
    ap.add_argument("--tag", required=True)
    ap.add_argument("--only", default="")
    ap.add_argument("--effort", default="none", help="reasoning effort; '' to omit")
    ap.add_argument("--workers", type=int, default=12)
    ap.add_argument("--retry", action="store_true", help="rerun only the failed records of an existing <tag>.jsonl")
    ap.add_argument("--sets", default="dataset.json,holdout.json" if LANG == "en" else f"{LANG}/items.json",
                    help="comma-separated item files in eval/")
    a = ap.parse_args()

    data = {}
    for fn in a.sets.split(","):
        for mode, items in json.load(open(os.path.join(ROOT, "eval", fn), encoding="utf-8")).items():
            data.setdefault(mode, []).extend(items)
    only = set(filter(None, a.only.split(",")))
    jobs = []
    for mode, items in data.items():
        for it in items:
            if only and it["id"] not in only:
                continue
            for m, style in tasks_for(mode):
                for model in a.models:
                    jobs.append((model, m, style, it))

    key = api_key() if any(not m.startswith("claude") for m in a.models) else ""
    claude_key = os.environ.get("SAYSO_CLAUDE_KEY", "")
    os.makedirs(RESULTS, exist_ok=True)
    out_path = os.path.join(RESULTS, f"{a.tag}.jsonl")

    def run(job):
        model, mode, style, it = job
        user = build_input(mode, style, user_turn(mode, it)) if style else it["text"]
        if model.startswith("claude"):
            res = stream_claude(claude_key, model, build_prompt(mode, style, claude=True), user)
        else:
            res = stream(key, model, build_prompt(mode, style), user, a.effort)
        return {"model": model, "mode": mode, "style": style or "grammar", "id": it["id"],
                "input": it["text"], "effort": a.effort, **res}

    kept = []
    if a.retry:
        old = [json.loads(l) for l in open(out_path, encoding="utf-8")]
        kept = [r for r in old if "error" not in r]
        failed = {(r["model"], r["mode"], r["style"], r["id"]) for r in old if "error" in r}
        jobs = [j for j in jobs if (j[0], j[1], j[2] or "grammar", j[3]["id"]) in failed]
    done = 0
    with open(out_path, "w", encoding="utf-8") as f, ThreadPoolExecutor(a.workers) as ex:
        for rec in kept:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
        for rec in ex.map(run, jobs):
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
            done += 1
            if "error" in rec:
                print(f"[{done}/{len(jobs)}] {rec['model']} {rec['id']} {rec['style']}: {rec['error'][:200]}", file=sys.stderr)
    print(f"wrote {out_path} ({len(jobs)} runs)")


if __name__ == "__main__":
    main()
