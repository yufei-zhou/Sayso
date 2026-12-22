# Sayso prompt and model evaluation

Standard: [../QUALITY.md](../QUALITY.md). Prompts: [../prompts/](../prompts/) (current = v16; earlier versions in `prompts-v*`).

## Data
- `dataset.json` — 62 dev items (27 polish with gold grammar errors, 20 reply, 15 zh).
- `holdout.json` — 35 held-out items, never used while editing prompts.

## Scripts
- `run.py --models … --tag … [--effort none]` — streams every item × task via the Responses API, records TTFT/total/tokens. `SAYSO_PROMPTS=dir` selects a prompt version.
- `score.py results/<tag>.jsonl` — latency, format checks, grammar precision/recall against gold.
- `aggregate.py` — combines blind rubric scores (`results/scores-*.json` + `judge-key.json`) into per-config quality.

## Method notes
- Pairwise LLM judging showed strong position bias (the A slot won ~3:1 when one prompt was A). Rubric judging scores each output on its own instead.
- Compare prompt versions only within the same judging batch; absolute scores drift between judge runs (v7-sol scored 0.669 in round 1, 0.623 in round 2).

## Results (gpt-6.1-sol unless noted)
Round 1 (one batch, all configs, v7 prompts):

| config | gate | voice | teach | score | TTFT p50 | total p50 |
|---|---|---|---|---|---|---|
| v7 gpt-6.1-sol | 97% | 3.46 | 3.40 | 0.669 | 1.1s | 2.1s |
| v7 gpt-6.1-terra | 96% | 3.19 | 3.15 | 0.616 | 1.0s | 1.7s |
| v7 gpt-6-luna | 91% | 3.19 | 3.03 | 0.565 | 0.6s | 1.2s |
| v6 gpt-6.1-sol | 95% | 3.67 | 3.16 | 0.655 | 1.0s | 1.9s |

gpt-6-luna at effort=low: better grammar check but TTFT 1.3–1.6s, slower than Sol; dropped.

Round 2 (same batch): v8 0.634 vs v7 0.623 overall; holdout 0.646 vs 0.587.

## Decision
- Default **gpt-6.1-sol**, reasoning effort `low` (its minimum). Terra is 8% lower in quality with similar TTFT; Luna is 16% lower. Rule from QUALITY.md: switch to a faster model only if within 5% quality and ≥30% faster.
- Fallbacks in settings: gpt-6.1-terra (effort low), gpt-6-luna (effort none).
- Grammar check: Sol precision 1.00, recall ~0.89 on 46 gold errors.

## Known remaining weaknesses
Occasional trivial notes (take a look, that sucks), sharp voice sometimes flat on short inputs, rare misreadings in reply ("the city" → "which city?").

## Round 3: highlight-only output (v9, 2026-11-08)
The app no longer shows explanations: outputs end with 1–2 phrases to highlight, grammar reasons are English and shown on hover. Prompts: `prompts-v9`. Same-batch rubric judging of all three models:

| model | gate | voice | teach | highlights valid | score | TTFT p50 | total p50 |
|---|---|---|---|---|---|---|---|
| gpt-6.1-sol | 96% | 3.58 | 3.67 | 91% | 0.695 | 1.0s | 1.4–1.7s |
| gpt-6.1-terra | 98% | 3.20 | 3.36 | 89% | 0.633 | 0.8s | 1.2s |
| gpt-6-luna | 90% | 3.09 | 3.15 | 77% | 0.550 | 0.6s | 1.0s |

Default stays gpt-6.1-sol. The app drops highlights that don't occur in the text (and normalizes quotes), which covers most invalid ones; the remaining weakness is sometimes highlighting a basic phrase instead of the fix.

## Round 4: prompt review fixes (v11, v12, 2026-11-08)
An independent review (Fable) found the few-shot examples contradicting the rules: invented facts and bolted-on jokes in Reply, trivial or non-verbatim highlights, a stretched spelling taught as a phrase. Clear bugs were fixed in place (v10b = v10 + verbatim highlight, 6-word limit, "suggest that I"). Then:
- **v11**: rewrote the offending examples; Reply allows a plain cooperative yes/no and no longer says "ask a question instead"; register rule in Polish; Chill rules merged and an emoji may end a message; format rule says "give just 1 when only one is worth it"; Sharp told that a plain deadpan version is fine on short inputs.
- **v12**: v11 but with the v10 Sharp voice file, plus "get there through word choice and framing, never by adding a quip, condition or detail".

Same-batch rubric judging, gpt-6.1-sol, 200 outputs per config (`make_judge.py r4-v10b r4-v11 r4-v12`, scores in `results/round4b`):

| config | gate | voice | teach | forced | highlights valid | score | dev | holdout |
|---|---|---|---|---|---|---|---|---|
| v10b | 94% | 3.58 | 3.65 | 2% | 80% | 0.670 | 0.665 | 0.680 |
| v11 | 97% | 3.29 | 3.60 | 0% | 82% | 0.656 | 0.644 | 0.676 |
| **v12** | 96% | 3.56 | 3.67 | 2% | 85% | **0.688** | 0.686 | 0.691 |

v11 made Sharp flat (voice 2.93, "plain for sharp" ×18). v12 keeps Sharp's voice and gains in Reply (0.636 vs 0.583) and Chill (0.697 vs 0.664). Latency unchanged (TTFT p50 ~1.0s). **v12 adopted.** Grammar check unchanged: precision 1.00, recall 0.87–0.89.

## Round 5: "would a native really say this?" (v13–v15, 2026-11-09)
The goal was restated: learn how native speakers really talk in everyday life. QUALITY.md was rewritten around that
(native-likeness, register and "usable as is" are gates; the voice is secondary), and a new set, `scenarios.json`
(80 inputs with a `scene`: emails to professors, work chat, friends, landlord/support, Chinese to English), was added.
Judging uses `JUDGE.md` + `aggregate_native.py`; scores are **not comparable** with rounds 1–4.

Reading v12's outputs showed: Chill is solid; Sharp tacks a "clever" second sentence onto replies ("Let's keep it
simple" to customer support, "fair game" to a professor); emails to professors get turned into chat messages.
- **v13**: situation first (who it's for, which medium), everyday wording first, no extra clever sentence, emails stay
  emails, formal examples added. Fixed the above, but the two voices often came out identical.
- **v14**: voices told how to differ within a register (Sharp = concise and exact, Chill = warm), keep the tone of
  playful Chinese, offer a second natural option when the input is already native.
- **v15**: v14 + American wording, friend-like sympathy, stricter verbatim highlights that prefer what a learner
  wouldn't have come up with.

| set (same batch) | version | gate | native (1–5) | native ≥ 4 | try-hard | learn | score |
|---|---|---|---|---|---|---|---|
| scenarios, round 5a | v12 | 93% | 4.21 | 81% | 9% | 3.99 | 0.774 |
| | v13 | 99% | 4.49 | 94% | 0% | 3.65 | 0.821 |
| | v14 | 99% | 4.49 | 92% | 0% | 3.66 | 0.818 |
| scenarios, round 5b | v14 | 99% | 4.44 | 92% | 0% | 3.72 | 0.822 |
| | **v15** | 99% | 4.41 | 92% | 0% | 3.83 | 0.823 |
| old holdout (never tuned on), 5b | v12 | 87% | 4.24 | 84% | 7% | 3.72 | 0.731 |
| | **v15** | 99% | 4.42 | 89% | 0% | 3.50 | 0.801 |

**v15 adopted.** Biggest gain: Sharp (holdout 0.627 → 0.778; gate 76% → 100%). Speed and grammar check unchanged
(TTFT p50 ~1.1 s; precision 1.00, recall 0.87). Known weak spots: highlights are sometimes ordinary (learn ≈ 3.5–3.8),
Chinese slang with no English equivalent (卷, 社死) comes out explained rather than said, and the judges are language
models, not native speakers.

## Latency note (2026-11-10): one mode × voice suddenly taking 5–10 s
Polish + Sharp started taking 5–10 s to show its first word while every other combination took ~1.2 s, with zero
reasoning tokens. Cause: OpenAI routes requests by the beginning of the prompt (for its prompt cache), and the machines
serving that particular beginning were backed up. The identical request with one invisible whitespace character in
front of the instructions came back in ~1.3 s; a random `prompt_cache_key` did not help. The app now (1) starts each
request's instructions with a randomly chosen invisible prefix and (2) sends a second request down another route if no
text has arrived after 2 s, using whichever answers first (`OpenAIClient.stream`). `events.log` records per-stream
timings (`run: … sharp first=… done=…`) and each second-route attempt, never the text.

## Round 6: do the few-shot examples help? (2026-11-11)
Same prompts (v15) with and without `examples.json`, on the 80 scenarios + the 38-item holdout, one blind batch,
236 outputs each (`results/round6`).

| | gate | native | learn (highlights) | voice | score | prompt tokens | first word p50 (Sharp / Chill) |
|---|---|---|---|---|---|---|---|
| with examples | 98% | 4.56 | 3.85 | 4.14 | 0.837 | ~1330 | 1.47 s / 1.27 s |
| without | 99% | 4.52 | 3.95 | 4.22 | 0.852 | ~1100 | 1.55 s / 1.31 s |

Paired difference (with − without): score −0.015 (95% CI −0.036…+0.006), highlights' learning value −0.10
(CI −0.19…−0.01), native-likeness +0.04 (CI −0.03…+0.12). The examples don't help any more: the written rules now
carry the behaviour, and the examples nudge the model toward the same few highlight phrases. Format compliance is the
same without them. **v16 = v15 without examples, adopted.** The app no longer sends or edits examples at all (removed from the
Settings › Prompts list on 2026-11-14, since writing them meant hand-editing JSON); `eval/run.py` still accepts an
optional `examples.json` in a prompt folder for experiments.

## v20: never answer the input (2026-11-14)
"红肉用英文怎么说" in 中→En came back as "Red meat." — the model answered the question instead of saying it in
English. `questions.json` (8 Chinese, 4 English question/request inputs) showed the same for "帮我写一封请假邮件" (it
wrote the email), "How to say hongshao rou in English?" (it answered) and "Can you help me write a email…" (Sharp
replied as an assistant). v20 adds one rule to `zh.md` and `polish.md`: the input is always something the user wants
to say, so a question or request is translated/rewritten as that question or request, never answered or carried out.
All 24 outputs on `questions.json` are now the question itself ("How do you say "red meat" in English?"). On the 81
Polish/中→En items of the scenarios and holdout sets: no format problems, mean text similarity to v19 0.90, and the
differences read as ordinary sampling variation (not judged blind).

## Round 8: Claude models vs Sol (2026-12-08)
The app can now use a Claude key (`sk-ant-…`) as well as an OpenAI key. Same prompts (v20), the 80 scenarios + the
38-item holdout, 236 outputs per config, one blind batch (`make_judge.py q-sol q-sonnet_low_between_tools q-opus_low`,
scores in `results/round8`). Grammar check on the 27 gold Polish items of `dataset.json` (`g-*.jsonl`). Claude runs
used `run.py` with `model@effort:thinking`; the account's concurrency limit forced retries, timed on the final attempt.

| config | gate | native | learn | voice | score | first word p50 | done p50 | grammar P / R | leaked reasoning |
|---|---|---|---|---|---|---|---|---|---|
| **gpt-6.1-sol** (low) | 100% | 4.63 | 3.87 | 4.09 | **0.855** | 1.1 s | 1.5–1.7 s | 1.00 / 0.90 | 0 |
| claude-sonnet-5-5 (low, thinking off) | 93% | 4.56 | 3.79 | 4.22 | 0.788 | 0.6 s | 0.9 s | 0.88 / 0.93 | 0 |
| claude-opus-5-5 (low) | 90% | 4.40 | 4.14 | 4.33 | 0.797 | 0.6 s | 1.0 s | 0.97 / 0.93 | 10 of 290 |

Not judged: claude-haiku-5-5 (format broken in ~16% of outputs with thinking on or off: no `---`, 3–8 highlights,
answers several times too long; grammar P/R 0.89 / 0.80); Opus at effort medium (first word 2.4 s, still leaks);
Sonnet with adaptive thinking at low (leaks 6 of 290, grammar precision 0.85). The leaks are the model drafting and
critiquing out loud in the answer ("Hmm, that adds…"); with thinking switched off (Sonnet `between_tools`) it never
happened.

Sonnet's gate failures: added content the user didn't say (11, e.g. "fell behind", "that wasn't fair", a promised
date) and `[Name]` placeholders in emails (4); formal scenes passed only 75%. Opus has the same additions plus the
leaks. Both are 7–8% below Sol, outside the 5% rule, even though the judges are Claude models. **Default stays
gpt-6.1-sol.** Claude stays supported with Sonnet (thinking off) as its model.

## Round 9: Claude 5.6 (2026-12-22)
Sonnet 5.5 → 5.6 for Claude keys. 5.6 rejects `between_tools` (thinking can't be turned off), so the round 8 setup had
to change. Same sets as round 8, plus French, which Claude had not been tested on. Judges: Claude subagents, blind.

Leaked drafts (a second version, "Hmm…", a note about the answer) decide the settings, English and French together:

| claude-sonnet-5-6 | leaked | total p50 English / French |
|---|---|---|
| low | 4 of 384 French, 0 of 290 English | 1.0 s / 1.4 s |
| low + `prompts/_claude.md` | 3 of 418 | 0.9 s / 1.3 s |
| **medium + `prompts/_claude.md`** (shipped) | **0 of 546** | 1.3 s / 2.2 s |

`_claude.md` alone looked perfect in its first 384 French runs and then leaked: rates near 1% need several hundred runs.

Shipped setup vs Sonnet 5.5 (low, thinking off), same batch (`results/round9`, `results/fr/round4`):

| | gate | native | learn | voice | score | difference (95% CI) |
|---|---|---|---|---|---|---|
| English 5.5 | 91% | 4.50 | 3.75 | 4.13 | 0.763 | |
| **English 5.6** | 98% | 4.48 | 4.15 | 4.33 | **0.851** | +0.088 (+0.046…+0.133) |
| French 5.5 | 88% | 4.34 | 4.05 | 4.38 | 0.741 | |
| **French 5.6** | 98% | 4.58 | 4.31 | 4.58 | **0.884** | +0.142 (+0.088…+0.202) |

By mode, English Polish +0.111, Reply +0.148, 中→En −0.004 (−0.060…+0.054, no change); French Polish +0.083, Reply
+0.274, 中→Fr +0.103. Grammar P / R: English 0.88 / 0.93 → 0.94 / 0.97, French 0.78 / 1.00 → 0.90 / 0.90 (one of the two
French misses is only a boundary mismatch). A2 fit 4.52 → 4.43. Sol was not in this batch, so its 0.855 from round 8 is
not directly comparable.

Opus 5.6 (low, English only, no `_claude.md`): 0.819 against 0.826 for Sonnet 5.6 at the same setup (`round9/first`),
and one leaked "Correction:" in 290. Not offered.

The second-route timer waits 4 s for Claude (2 s for OpenAI): about 45% of French answers start after 2 s.

## Round 10: Sol 6.2 vs 6.1 (2026-12-22)
Both at effort low, all outputs fresh and run at the same time (`q10-*`, `g10-*`, `fr10-*`), judged blind by Claude
subagents (`results/round10`, `results/fr/round5`).

| | gate | native | learn | voice | score | difference (95% CI) | total p50 / p90 |
|---|---|---|---|---|---|---|---|
| English 6.1 | 100% | 4.55 | 4.17 | 4.41 | 0.877 | | 1.8 s / 2.8 s |
| **English 6.2** | 99% | 4.49 | 4.20 | 4.37 | 0.868 | −0.009 (−0.030…+0.011) | **1.1 s / 1.4 s** |
| French 6.1 | 99% | 4.46 | 4.23 | 4.27 | 0.862 | | 1.9 s / 3.3 s |
| **French 6.2** | 99% | 4.48 | 4.22 | 4.35 | 0.868 | +0.006 (−0.022…+0.034) | **1.1 s / 1.3 s** |

Same quality, about 40% faster. English Reply came out lower at first (−0.040, −0.088…+0.002), so it was run and judged
again (`r10-*`, `results/round10/replies`): 0.876 against 0.860 (+0.016, −0.011…+0.042). The first gap was sampling. 6.2 at
medium effort scored the same as at low (0.874).

Grammar check: English unchanged (P 1.00 / R 0.93). In French 6.2 flagged « occupé avec une deadline » every time, so
`fr/grammar.md` now lists English words French people use as correct: P 1.00 / R 0.96 over 8 repeats of items + holdout,
the same as 6.1 had with the old prompt (Terra and Luna were not rerun). **Sol is now gpt-6.2-sol.**

## French (2026-12-16)

`SAYSO_EVAL_LANG=fr` points run.py, score.py, make_judge.py and aggregate_native.py at the French prompts
(`prompts/fr`), the French items (`eval/fr/items.json`: polish 28 with gold grammar errors, 11 of them clean; reply 18;
zh 18) and `eval/results/fr`. Judges use `eval/fr/JUDGE.md` (the same rubric, judged as a native speaker from France).
`eval/fr/holdout.json` (14 sentences, 7 clean) checks the grammar prompt on errors it was not tuned on.

Sol (gpt-6.1-sol, low), blind Claude judges, 128 outputs per version (v1 and v2 judged together):

| version | score | gate | native | native ≥4 | learn | voice |
|---|---|---|---|---|---|---|
| v1 (first draft) | 0.796 | 94% | 4.41 | 87% | 4.02 | 4.16 |
| v2 | 0.856 | 98% | 4.49 | 96% | 4.14 | 4.27 |

(English, round 8: 0.855.) v2 fixed what the judges flagged in v1: gender agreement guessed for the user (« Désolé »,
« convaincu ») — now follow the input, else wording without agreement; French email form (« Bonjour, », never
« Cher Professeur », greeting and sign-off on their own lines); English calques in replies (« Avec plaisir, mais… »);
bookish substitutes for words French people say in English at work (« échéance » for deadline); highlights copied from
the message being answered. v3 (shipped, not judged again; spot-checked) keeps tu with a manager who uses tu and uses
Madame/Monsieur only when the input shows which.

A2 (the user's level, 2026-12-16): v4 adds a LEVEL section (the simplest way a native would say it, short sentences,
no rare idioms or opaque slang), keeps Polish close to the user's own sentences, limits Chill to the most common casual
words and asks for highlights an A2 learner can reuse at once. The judges gained a `level` field (fit for an A2 learner,
1–5). v3 vs v4, judged together:

| version | score | gate | native | learn | A2 fit |
|---|---|---|---|---|---|
| v3 | 0.814 | 95% | 4.39 | 4.20 | 4.26 |
| v4 | 0.821 | 95% | 4.42 | 4.18 | 4.71 |

v5 (shipped; not judged again) moves the gender rule into the voice files with concrete swaps (« pardon » for désolé,
« j'ai déjà un truc » for je suis pris): words agreeing with an unknown user went from 3 real cases in v4 to 0 (checked
by script and by hand). It also ends formal emails with « Bien cordialement, » and fixes the 佛系 / 笑死 examples.

Grammar check: precision 1.00 throughout; recall 0.76 → 0.95 after adding the easy-to-miss list (pas de after a
negation, object pronouns, « si non », re- verbs). Holdout: recall 0.86 → 1.00, no false alarms on the 7 clean sentences.
TTFT p50 about 1.0 s, as in English.
