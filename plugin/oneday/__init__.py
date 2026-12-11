"""OneDay agent plugin. Only documented PluginContext surface is used."""
import json, logging
log = logging.getLogger(__name__)
from . import core, feed_ideas, phase3

def _db(): return core.connect()
def _push_send(args, **_kw):
    return core.push_send(_db(), args.get("title", ""), args.get("body", ""), args.get("installation"))
def _feed_publish(args, **_kw): return feed_ideas.feed_publish(_db(), args)
def _idea_propose(args, **_kw):
    return feed_ideas.idea_create(_db(), {**args, "source": "generated"})
def _activity(kind):
    def hook(**kw):
        try: feed_ideas.activity_record(_db(), kind, kw.get("session_id"), kw.get("tool_name"))
        except Exception: pass  # approximate ledger must never break a turn
    return hook

def _tool(name, desc, props, required, handler):
    # Host tool-result contract: handlers must return str.
    # Returning dict fails with tool_result_contract AFTER the
    # side effect ran (2026-12-12 NAS: deliver_file landed in
    # catalog/inbox while the agent was told it failed).
    def wrapped(args, **kw):
        out = handler(args, **kw)
        return out if isinstance(out, str) else json.dumps(
            out, ensure_ascii=False, default=str)
    return dict(name=name, toolset="oneday",
        schema={"name": name, "description": desc,
                "parameters": {"type": "object", "properties": props, "required": required}},
        handler=wrapped, description=desc)

def _post_card(args, **_kw):
    try: return {"fence": phase3.card_fence(args)}
    except ValueError as e: return {"error": str(e)}
def _memory_list(args, **_kw):
    return phase3.memory_list(_db(), args.get("target"))
def _memory_save(args, **_kw):
    try:
        return phase3.memory_create(_db(), args.get("target", "memory"),
                                    args.get("content", ""), args.get("id"))
    except ValueError as e: return {"error": str(e)}
def _deliver_file(args, **_kw):
    return core.deliver_file(_db(), args.get("path", ""), args.get("title"))
def _feed_brief(args, **_kw):
    return feed_ideas.feed_brief_get(_db())
def _device(tool):
    def handler(args, **_kw):
        return phase3.device_tool_call(
            _db(), tool, args, wait_seconds=args.get("wait_seconds", 0))
    return handler

def register(ctx) -> None:
    ctx.register_tool(**_tool("oneday_post_card",
        "Validate a declarative static card and return its oneday-card "
        "fence; include the fence verbatim in the reply. Options use "
        "clarify, connect uses connection.request, never a card. "
        "For kind=file, data.delivery_id is required: first call "
        "oneday_deliver_file, then post the file card with "
        "delivery_id set to the returned sha256 (and name set to "
        "file_name) — delivering alone only registers the file in "
        "the library/inbox, the fence is what shows the file card "
        "in the chat bubble.",
        {"id": {"type": "string"}, "kind": {"type": "string"},
         "title": {"type": "string"}, "data": {"type": "object"}},
        ["id", "kind", "data"], _post_card))
    for tool in phase3.DEVICE_TOOLS:
        ctx.register_tool(**_tool(f"oneday_device_{tool}",
            f"Ask the phone for {tool} (grant lives on the phone, "
            "default off; wait-v1 lease while it is away)",
            {"wait_seconds": {"type": "number"}}, [], _device(tool)))
    ctx.register_tool(**_tool("oneday_push_send", "Send a sealed push via the OneDay relay",
        {"title": {"type": "string"}, "body": {"type": "string"}, "installation": {"type": "string"}},
        ["title", "body"], _push_send))
    ctx.register_tool(**_tool("oneday_feed_publish",
        "Publish one feed unit. Sources must be real URLs present in body_md.",
        {"title": {"type": "string"}, "body_md": {"type": "string"}, "summary": {"type": "string"},
         "category": {"type": "string"}, "why": {"type": "string"},
         "sources": {"type": "array", "items": {"type": "object"}}},
        ["title", "body_md"], _feed_publish))
    ctx.register_tool(**_tool("oneday_idea_propose", "Propose one idea (14-day expiry)",
        {"title": {"type": "string"}, "body": {"type": "string"}, "why": {"type": "string"},
         "category": {"type": "string"}}, ["title"], _idea_propose))
    # Memory island fix (sweep-b 1.9): App-written plugin memories
    # must be readable/writable by the agent, not just CRUD rows.
    ctx.register_tool(**_tool("oneday_memory_list",
        "List OneDay plugin memory entries the user saved in the app",
        {"target": {"type": "string"}}, [], _memory_list))
    ctx.register_tool(**_tool("oneday_memory_save",
        "Save a memory entry to the OneDay plugin memory (visible in the app)",
        {"target": {"type": "string"}, "content": {"type": "string"},
         "id": {"type": "string"}}, ["content"], _memory_save))
    ctx.register_tool(**_tool("oneday_deliver_file",
        "Register a file in the user's OneDay library and inbox. "
        "This alone does NOT show anything in the chat: after it "
        "returns, you MUST call oneday_post_card with kind=file "
        "and data={delivery_id: <returned sha256>, name: "
        "<returned file_name>}, then include the returned "
        "oneday-card fence verbatim in your reply so the user "
        "sees a downloadable file card. Never write MEDIA: lines "
        "or bare file paths as the delivery.",
        {"path": {"type": "string"}, "title": {"type": "string"}},
        ["path"], _deliver_file))
    ctx.register_tool(**_tool("oneday_feed_brief",
        "Read the user's feed brief / following preferences",
        {}, [], _feed_brief))
    for hook, kind in (("on_session_start", "session_start"), ("on_session_end", "session_end"),
                       ("post_tool_call", "tool"), ("post_llm_call", "llm")):
        try: ctx.register_hook(hook, _activity(kind))
        except Exception: pass
    # Native cron drives generation; prompt-type agent session calls the tools.
    try:
        from cron.plugin_api import ensure_named_job
        ensure_named_job("oneday-feed-daily",
            prompt=("First call oneday_feed_brief to read the user's feed brief and follow it, research, then publish "
                    "at most 3 feed units with oneday_feed_publish (only real source URLs present "
                    "in body_md) and propose at most 3 ideas with oneday_idea_propose."),
            schedule="0 8 * * *")
    except Exception:
        # Not swallowed: without the cron job feed generation never
        # runs on schedule, and that must be visible in host logs.
        log.exception("oneday: ensure_named_job('oneday-feed-daily') "
                      "failed; scheduled feed generation is NOT armed")
