"""OneDay agent plugin. Only documented PluginContext surface is used."""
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
    return dict(name=name, toolset="oneday",
        schema={"name": name, "description": desc,
                "parameters": {"type": "object", "properties": props, "required": required}},
        handler=handler, description=desc)

def _post_card(args, **_kw):
    try: return {"fence": phase3.card_fence(args)}
    except ValueError as e: return {"error": str(e)}
def _device(tool):
    def handler(args, **_kw):
        return phase3.device_tool_call(
            _db(), tool, args, wait_seconds=args.get("wait_seconds", 0))
    return handler

def register(ctx) -> None:
    ctx.register_tool(**_tool("oneday_post_card",
        "Validate a declarative static card and return its oneday-card "
        "fence; include the fence verbatim in the reply. Options use "
        "clarify, connect uses connection.request, never a card.",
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
    for hook, kind in (("on_session_start", "session_start"), ("on_session_end", "session_end"),
                       ("post_tool_call", "tool"), ("post_llm_call", "llm")):
        try: ctx.register_hook(hook, _activity(kind))
        except Exception: pass
    # Native cron drives generation; prompt-type agent session calls the tools.
    try:
        from cron.plugin_api import ensure_named_job
        ensure_named_job("oneday-feed-daily",
            prompt=("Read the feed brief via the OneDay plugin context, research, then publish "
                    "at most 3 feed units with oneday_feed_publish (only real source URLs present "
                    "in body_md) and propose at most 3 ideas with oneday_idea_propose."),
            schedule="0 8 * * *")
    except Exception:
        pass  # host without cron plugin_api: feed stays manual, status says queued_cron
