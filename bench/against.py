#!/usr/bin/env -S uv run --script
# /// script
# requires-python = "==3.12.*"
# dependencies = ["pyyaml", "annotated-types==0.8.0", "anyio==4.16.0", "certifi==2026.11.20", "charset-normalizer==3.5.3", "distro==1.9.0", "graphiti-core==0.32.1", "h11==0.16.0", "httpcore==1.0.9", "httpcore2==2.18.0", "httpx==0.29.0", "httpx2==2.18.0", "idna==3.21", "jiter==0.19.0", "neo4j==6.4.1", "numpy==2.5.5", "openai==3.65.0", "posthog==8.13.0", "pydantic==2.14.4", "pydantic-core==2.50.5", "python-dotenv==1.2.4", "pytz==2026.6", "relate-db==1.0.1", "requests==2.34.2", "sniffio==1.3.1", "tenacity==9.2.1", "truststore==0.10.5", "typing-extensions==4.16.0", "typing-inspection==0.4.5", "urllib3==2.8.0"]
# ///
"""The memory cases through Graphiti, with a Claude model on your own login as its LLM.

    bench/against.py [--only kind|id ...] [--model claude-haiku-5-5] [--label L]

Graphiti runs its own add_episode pipeline on an embedded database that lives only for the case. Every LLM request it
makes goes to `claude -p` with no tools. Embeddings come from LM Studio. Seeds are written straight into its graph,
with no model. Scored by neutral.py. Telemetry is off."""

import argparse
import asyncio
import json
import os
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

os.environ.update(GRAPHITI_TELEMETRY_ENABLED="false", EMBEDDING_DIM="768", SEMAPHORE_LIMIT="3")

import yaml  # noqa: E402
from graphiti_core import Graphiti  # noqa: E402
from graphiti_core.cross_encoder.client import CrossEncoderClient  # noqa: E402
from graphiti_core.driver.relate_driver import RelateDriver  # noqa: E402
from graphiti_core.edges import EntityEdge  # noqa: E402
from graphiti_core.embedder.openai import OpenAIEmbedder, OpenAIEmbedderConfig  # noqa: E402
from graphiti_core.llm_client.client import LLMClient  # noqa: E402
from graphiti_core.llm_client.config import LLMConfig  # noqa: E402
from graphiti_core.nodes import EntityNode, EpisodeType, EpisodicNode  # noqa: E402
from graphiti_core.utils.bulk_utils import add_nodes_and_edges_bulk  # noqa: E402

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import neutral  # noqa: E402

GROUP = "case"
LIMIT = 600   # seconds for one LLM call
# One general policy, written after seeing the run at Graphiti's defaults, and given one try.
INSTRUCTIONS = ("Record every particular thing, person or place the speaker says they have, make, keep, know or are, "
                "even when it is named with an ordinary noun. Attach each fact to the thing it is about. Record "
                "nothing from greetings, questions or hypotheticals.")


class ClaudeCode(LLMClient):
    """Graphiti's LLM requests, answered by `claude -p`: no tools, no settings, nothing saved."""

    def __init__(self, model, workdir):
        super().__init__(LLMConfig(model=model, small_model=model))
        self.workdir, self.log = workdir, []

    async def _generate_response(self, messages, response_model=None, max_tokens=0, model_size=None, *, model=None):
        system = "\n\n".join(m.content for m in messages if m.role == "system")
        asked = "\n\n".join(m.content for m in messages if m.role != "system")
        command = ["claude", "-p", "--model", self.config.model, "--output-format", "json", "--tools", "",
                   "--strict-mcp-config", "--setting-sources", "project", "--disable-slash-commands",
                   "--no-session-persistence", "--system-prompt", system]
        if response_model is not None:
            command += ["--json-schema", json.dumps(response_model.model_json_schema())]
        env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDECODE", "CLAUDE_CODE_"))}
        start = time.time()
        entry = {"asked": response_model.__name__ if response_model else "text"}
        self.log.append(entry)
        process = await asyncio.create_subprocess_exec(
            *command, cwd=self.workdir, env=env, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        try:
            out, err = await asyncio.wait_for(process.communicate(asked.encode()), LIMIT)
        except asyncio.TimeoutError:
            process.kill()
            entry.update(seconds=round(time.time() - start, 1), failed=f"no answer in {LIMIT} s")
            raise
        entry["seconds"] = round(time.time() - start, 1)
        try:
            reply = json.loads(out)
            entry["cost"] = reply.get("total_cost_usd", 0)
            if reply.get("is_error"):
                raise RuntimeError(f"claude: {str(reply.get('result'))[:200]}")
            if response_model is None:
                return {"content": reply["result"]}
            found = reply.get("structured_output")
            if found is None:
                text = reply["result"]
                found = json.loads(text[text.index("{"):text.rindex("}") + 1])
            response_model.model_validate(found)
            return found
        except Exception as error:
            entry["failed"] = f"{type(error).__name__}: {str(error)[:200]} {err.decode()[-200:]}".strip()
            raise


class NoReranker(CrossEncoderClient):
    async def rank(self, query, passages):
        return [(p, 1.0) for p in passages]


async def seed(graph, case, past):
    nodes, edges = {}, []
    for name, type_, title, properties in case.get("seed") or []:
        plain = {k: v for k, v in properties.items() if not isinstance(v, list)}
        summary = f"{title} is a {type_}." + "".join(f" {k}: {v}." for k, v in plain.items())
        nodes[name] = EntityNode(name=title, group_id=GROUP, labels=["Entity"], summary=summary, created_at=past)
    for name, _, title, properties in case.get("seed") or []:
        for relation, targets in properties.items():
            for target in targets if isinstance(targets, list) else []:
                words = "".join(f" {c.lower()}" if c.isupper() else c for c in relation)
                edges.append(EntityEdge(
                    name=words.upper().replace(" ", "_"), fact=f"{title} is {words} {nodes[target].name}",
                    source_node_uuid=nodes[name].uuid, target_node_uuid=nodes[target].uuid, group_id=GROUP,
                    created_at=past, valid_at=past, episodes=[]))
    for node in nodes.values():
        await node.generate_name_embedding(graph.embedder)
    for edge in edges:
        await edge.generate_embedding(graph.embedder)
    if nodes:
        await add_nodes_and_edges_bulk(graph.driver, [], [], list(nodes.values()), edges, graph.embedder)
    for n, (who, text) in enumerate(case.get("said") or []):
        await EpisodicNode(name=f"turn {n}", group_id=GROUP, source=EpisodeType.message, source_description="chat",
                           content=f"{'user' if who == 'you' else 'assistant'}: {text}", entity_edges=[],
                           created_at=past + timedelta(minutes=n), valid_at=past + timedelta(minutes=n)).save(graph.driver)


async def state(graph):
    nodes = await EntityNode.get_by_group_ids(graph.driver, [GROUP])
    try:
        edges = await EntityEdge.get_by_group_ids(graph.driver, [GROUP])
    except Exception as error:
        if "NotFound" not in type(error).__name__:
            raise
        edges = []
    entities = {}
    for n in nodes:
        attributes = " ".join(f"{k} {v}" for k, v in (n.attributes or {}).items() if "embedding" not in k)
        entities[n.uuid] = {"name": n.name, "text": f"{n.name} {n.summary} {attributes}", "now": f"{n.name} {attributes}"}
    facts = [{"a": e.source_node_uuid, "b": e.target_node_uuid, "text": e.fact,
              "current": e.invalid_at is None and e.expired_at is None} for e in edges]
    return {"entities": entities, "facts": facts}


async def run_case(case, args):
    with tempfile.TemporaryDirectory() as work:
        llm = ClaudeCode(args.model, work)
        embedder = OpenAIEmbedder(OpenAIEmbedderConfig(
            embedding_model=args.embedder, embedding_dim=768, api_key="local", base_url=args.lmstudio + "/v1"))
        graph = Graphiti(graph_driver=RelateDriver(":memory:"), llm_client=llm, embedder=embedder, cross_encoder=NoReranker())
        errors, start = [], time.time()
        try:
            await graph.build_indices_and_constraints()
            now = datetime.now(timezone.utc)
            await seed(graph, case, now - timedelta(days=1))
            before = await state(graph)
            try:
                await graph.add_episode(name=case["id"], episode_body=f"user: {case['say']}", source_description="chat",
                                        reference_time=now, source=EpisodeType.message, group_id=GROUP,
                                        custom_extraction_instructions=INSTRUCTIONS if args.instructed else None)
            except Exception as error:
                errors.append(f"{type(error).__name__}: {str(error)[:300]}")
            after = await state(graph)
        finally:
            await graph.close()
        wrong = neutral.grade(case, before, after) + (["pipeline error"] if errors else [])
        return {"id": case["id"], "kind": case["kind"], "neutral": wrong, "seconds": round(time.time() - start, 1),
                "llm": llm.log, "cost": sum(c.get("cost") or 0 for c in llm.log), "errors": errors,
                "state": {"before": before, "after": after}}


async def run(args):
    chosen = [c for c in yaml.safe_load((HERE / "memory.yaml").read_text())["cases"]
              if not args.only or {c["id"], c["kind"]} & set(args.only)]
    results = HERE / "results"
    results.mkdir(exist_ok=True)
    out = results / f"{args.label}-{time.strftime('%Y%m%d-%H%M%S')}.jsonl"
    rows = []
    for case in chosen:
        rows.append(await run_case(case, args))
        r = rows[-1]
        with out.open("a") as f:
            f.write(json.dumps(r, default=str) + "\n")
        bad = sum("failed" in c for c in r["llm"])
        print(f"{'pass' if not r['neutral'] else 'FAIL'} {r['id']}: {len(r['llm'])} LLM calls ({bad} failed), "
              f"{r['seconds']} s {'; '.join(r['neutral'] + r['errors'])}", flush=True)
    calls = [c for r in rows for c in r["llm"]]
    print(f"on the neutral score {sum(not r['neutral'] for r in rows)}/{len(rows)}; {len(calls)} LLM calls, "
          f"{sum('failed' in c for c in calls)} failed; reported cost ${sum(r['cost'] for r in rows):.3f}\n{out}")


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--only", nargs="*")
    p.add_argument("--model", default="claude-haiku-5-5")
    p.add_argument("--embedder", default="text-embedding-embeddinggemma-300m")
    p.add_argument("--lmstudio", default="http://127.0.0.1:1234")
    p.add_argument("--label", default="graphiti")
    p.add_argument("--instructed", action="store_true", help="give Graphiti the general instruction above")
    asyncio.run(run(p.parse_args()))


if __name__ == "__main__":
    main()
