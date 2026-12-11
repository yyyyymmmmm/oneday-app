"""OneDay agent plugin. Only documented PluginContext surface is used."""
from . import core

def _push_send(args, **_kw):
    db = core.connect()
    return core.push_send(db, args.get("title", ""), args.get("body", ""),
                          args.get("installation"))

def register(ctx) -> None:
    ctx.register_tool(
        name="oneday_push_send", toolset="oneday",
        schema={"name": "oneday_push_send",
                "description": "Send a sealed push notification via the OneDay relay",
                "parameters": {"type": "object",
                               "properties": {"title": {"type": "string"},
                                              "body": {"type": "string"},
                                              "installation": {"type": "string"}},
                               "required": ["title", "body"]}},
        handler=_push_send,
        description="Sealed push via OneDay relay (relay sees ciphertext only)")
