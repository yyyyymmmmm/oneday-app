"""有天 (Hodie). Keep the stable Hermes plugin id and wire names across upgrades."""
from contextlib import closing
import json
import logging

from . import core, feed_ideas, phase3, title_hook

log = logging.getLogger(__name__)
STRING = {"type": "string"}
BOOL = {"type": "boolean"}
TARGET = {"type": "string", "enum": ["user", "memory"]}
CONFIRM = {"type": "boolean", "description": "Only true after explicit user confirmation."}


def _activity(kind):
    def hook(**kw):
        try:
            with closing(core.connect()) as db:
                feed_ideas.activity_record(db, kind, kw.get("session_id"), kw.get("tool_name"))
        except Exception:
            log.debug("Hodie activity unavailable")
    return hook


def _tool(name, desc, props, required, handler):
    # Hermes requires a string, even for successful writes. Validate before side effects.
    def wrapped(args, **kw):
        try:
            if not isinstance(args, dict) or set(args) - props.keys() or set(required) - args.keys():
                raise ValueError("invalid arguments")
            for key, value in args.items():
                kind = props[key]["type"]
                clearing_brief = name == "oneday_feed_brief_update" and key == "text" and value == ""
                if kind == "string" and (not isinstance(value, str) or
                                         (key in required and not value.strip() and not clearing_brief)):
                    raise ValueError("invalid " + key)
                if kind == "boolean" and type(value) is not bool:
                    raise ValueError("invalid " + key)
                if "enum" in props[key] and value not in props[key]["enum"]:
                    raise ValueError("invalid " + key)
            if "confirm" in required and args.get("confirm") is not True:
                raise ValueError("explicit user confirmation required")
            with closing(core.connect()) as db:
                out = handler(db, args)
        except ValueError as exc:
            out = {"ok": False, "error": str(exc)}
        except Exception:
            out = {"ok": False, "error": "hodie_tool_unavailable"}
        return json.dumps(out, ensure_ascii=False, default=str)

    # Hermes resolves session.create(source="gui") using the local CLI policy.
    # Preserve opt-outs by declaring defaults, never rewriting platform_toolsets.
    return dict(name=name, toolset="oneday", handler=wrapped, description=desc,
                default_platforms=("cli", "desktop", "api_server", "cron"),
                schema={"name": name, "description": desc,
                        "parameters": {"type": "object", "properties": props,
                                       "required": required, "additionalProperties": False}})


def _device(tool):
    actions = phase3.ACTIONS[tool]
    props = {"installation": STRING, "action": {"type": "string", "enum": list(actions)},
             "wait_seconds": {"type": "number", "minimum": 0, "maximum": 30}}
    typed = {"latitude": {"type": "number"}, "longitude": {"type": "number"},
             "allDay": BOOL, "limit": {"type": "integer", "minimum": 1, "maximum": 20},
             "mode": {"type": "string", "enum": ["system", "light", "dark"]}}
    for fields in actions.values():
        props.update({key: typed.get(key, STRING) for key in fields})
    if actions.keys() & phase3.WRITES:
        props.update(confirm=CONFIRM, idempotency_key=STRING)
    usage = ", ".join(f"{action}({', '.join(fields)})" for action, fields in actions.items())
    desc = (f"Hodie phone {tool}: {usage}. Check oneday_device_list for grants. "
            "Use timezone-qualified ISO 8601 dates, list up to 14 days. Writes require "
            "explicit user consent, confirm=true and a stable idempotency_key. "
            "Only done with result.ok=true means success. Poll oneday_device_status.")
    return _tool("oneday_device_" + tool, desc, props, ["action"],
                 lambda db, a: phase3.device_tool_call(db, tool, a, a.get("wait_seconds", 0)))


def _files(db, args):
    limit = args.get("limit", 50)
    if type(limit) is not int or not 1 <= limit <= 100:
        raise ValueError("invalid limit")
    return core.catalog_list(db, args.get("before"), limit)


def _tools():
    yield _tool("oneday_computers",
                "Read this profile's saved computer aliases, capabilities and app selection. "
                "Verify the active browser/terminal target separately. Never returns credentials.",
                {}, [], lambda db, a: core.computers())
    yield _tool("oneday_device_list", "List Hodie phone installations, last seen and grants. "
                "If multiple, ask which phone. Push installations are separate.",
                {}, [], lambda db, a: phase3.device_list(db))
    yield _tool("oneday_device_status", "Read a specific phone request. "
                "Only done with result.ok=true means success.",
                {"request_id": STRING}, ["request_id"],
                lambda db, a: phase3.device_request_get(db, a["request_id"])
                or {"ok": False, "error": "no_such_request"})
    for tool in phase3.DEVICE_TOOLS:
        yield _device(tool)
    yield _tool("oneday_push_send",
                "Send one sealed push on request. A recorded notification or relay acceptance "
                "does not confirm delivery to a phone.",
                {"title": STRING, "body": STRING, "installation": STRING}, ["title", "body"],
                lambda db, a: core.push_send(db, a["title"], a["body"], a.get("installation")))
    sources = {"type": "array", "items": {"type": "object",
               "properties": {"url": STRING, "title": STRING}, "required": ["url"],
               "additionalProperties": False}}
    images = {"type": "array", "maxItems": feed_ideas.MAX_FEED_IMAGES,
              "description": "Optional public HTTPS images found on cited pages. On update, omit to keep or [] to clear.",
              "items": {"type": "object", "additionalProperties": False,
                        "required": ["url", "source_url"], "properties": {
                            "url": {"type": "string", "description": "Direct public HTTPS image link, no credentials."},
                            "source_url": {"type": "string", "description": "Exact HTTPS page URL from sources."}}}}
    def feed(name, properties, required, handler):
        return _tool(name, core.FEED_TOOLS[name], properties, required, handler)

    yield feed("oneday_feed_publish",
               {"title": STRING, "body_md": STRING, "summary": STRING, "category": STRING,
                "why": STRING, "sources": sources, "images": images}, ["title", "body_md"], feed_ideas.feed_publish)
    yield feed("oneday_feed_manage",
               {"action": {"type": "string", "enum": list(feed_ideas.FEED_ACTIONS)},
                "id": {"type": "integer", "minimum": 1, "description": "Exact feed post id, except for list."},
                "limit": {"type": "integer", "minimum": 1, "maximum": 200},
                "loved": {"type": "boolean", "description": "Required for love. False removes the like."},
                "title": STRING, "summary": STRING, "body_md": STRING,
                "sources": {**sources, "minItems": 1}, "images": images, "confirm": CONFIRM},
               ["action"], feed_ideas.feed_manage)
    yield feed("oneday_feed_brief", {}, [], lambda db, a: feed_ideas.feed_brief_get(db))
    yield feed("oneday_feed_brief_update", {"text": STRING, "confirm": CONFIRM}, ["text", "confirm"],
               lambda db, a: feed_ideas.feed_brief_put(db, a["text"]))
    idea = {"title": STRING, "body": STRING, "request_id": STRING}
    yield _tool("oneday_idea_propose", "推荐点子。Propose a generated idea that expires in 14 days.",
                {**idea, "why": STRING, "category": STRING}, ["title"],
                lambda db, a: feed_ideas.idea_create(db, {**a, "source": "generated"}))
    yield _tool("oneday_idea_save", "保存用户自己的点子。Save the user's own idea on request, without expiration.",
                idea, ["title"], lambda db, a: feed_ideas.idea_create(db, {**a, "source": "manual"}))
    yield _tool("oneday_ideas_list", "查看有天点子列表。Read saved and suggested ideas. Excludes archived items by default.",
                {"include_done": BOOL, "include_archive": BOOL}, [],
                lambda db, a: feed_ideas.ideas_list(db, **a))
    yield _tool("oneday_idea_manage",
                "管理有天点子。查看详情、编辑、归档、恢复、标记完成、删除。"
                "Use oneday_ideas_list first. Get one id and verify explicit user intent before any change. "
                "Use archive for a reversible dismissal. Delete permanently only with specific confirmation.",
                {"id": {"type": "integer", "minimum": 1},
                 "action": {"type": "string", "enum": list(feed_ideas.IDEA_ACTIONS)},
                 "title": STRING, "body": STRING, "category": STRING, "confirm": CONFIRM},
                ["action", "id"], feed_ideas.idea_manage)
    yield _tool("oneday_memory_list", "List Hodie app memories for this profile. Separate from Hermes native memory.",
                {"target": TARGET}, [], lambda db, a: phase3.memory_list(db, a.get("target")))
    yield _tool("oneday_memory_save", "Save an app memory on request. Supply id only to edit that specific entry. "
                "Never save credentials or secrets.",
                {"target": TARGET, "content": STRING, "id": STRING}, ["content"],
                lambda db, a: phase3.memory_create(db, a.get("target", "memory"), a["content"], a.get("id")))
    yield _tool("oneday_memory_delete", "Delete one exact app memory id only after confirmation.",
                {"id": STRING, "confirm": CONFIRM}, ["id", "confirm"],
                lambda db, a: phase3.memory_delete(db, a["id"]))
    yield _tool("oneday_files_list", "List visible Hodie library file names, sizes and delivery ids (sha256).",
                {"limit": {"type": "integer", "minimum": 1, "maximum": 100}, "before": {"type": "number"}},
                [], _files)
    yield _tool("oneday_deliver_file", "Deliver a requested workspace file. Then call oneday_post_card "
                "with kind=file and data={delivery_id: returned sha256, name: file_name}. "
                "Include the returned oneday-card fence verbatim in chat.",
                {"path": STRING, "title": STRING}, ["path"],
                lambda db, a: core.deliver_file(db, a["path"], a.get("title")))
    yield _tool("oneday_post_card", "Create a Hodie chat card (聊天卡片、地图导航、清单、商品购物车、酒店、航班、日程、信件、选图、文件). "
                "Use list.rows for choices, map.places with verified lat/lng, product.items for products or "
                "product with data.lines for a cart. Use connect only for known HTTPS service permissions. "
                "Use html for static previews or html_ref for registered HTML by SHA256 delivery_id. "
                "Never ask for passwords in a card. Return the oneday-card fence "
                "verbatim in the reply. A file needs delivery_id from oneday_deliver_file or oneday_files_list.",
                {"id": STRING, "kind": {"type": "string", "enum": sorted(phase3.ALLOWED_CARD_KINDS)},
                 "title": STRING, "data": {"type": "object"}},
                ["id", "kind", "data"], lambda db, a: {"fence": phase3.card_fence(a)})


def register(ctx) -> None:
    for tool in _tools():
        ctx.register_tool(**tool)
    for hook, kind in (("on_session_start", "session_start"), ("on_session_end", "session_end"),
                       ("post_tool_call", "tool"), ("post_llm_call", "llm")):
        ctx.register_hook(hook, _activity(kind))
    title_hook.register(ctx)
    # Optional daily feed generation belongs to the deployment flow, never to plugin import.
