"""Session title hook: first substantive turn -> <=12-char Chinese summary title.

Shape follows the auto-titler pattern (post_llm_call hook, background model
call, provenance-guarded write-back) with our own prompt and rules:
- Greeting/filler openers are skipped; titling waits for the first
  substantive user turn, so "Hi"/"你好" sessions get named after their topic.
- Native title_generation keeps its instant derived placeholder, but its
  model upgrade is switched off (model_upgrade_enabled=false) so the two
  writers never race; this hook is the only model titler.
- Manual renames (title_source='user') are never overwritten: the write is a
  single guarded UPDATE that only replaces empty/derived/placeholder titles.
- On plugin load, existing placeholder sessions (Hi/你好/未命名/empty) are
  backfilled in a bounded background batch from their stored history.
"""
from __future__ import annotations
import logging
import re
import sqlite3
import threading

from . import core

log = logging.getLogger(__name__)

MAX_TITLE_CHARS = 12
BACKFILL_LIMIT = 50

# Titles that carry no topic: native placeholders and greeting slices.
PLACEHOLDER_TITLES = {
    "", "hi", "hello", "hey", "你好", "您好", "在吗", "未命名", "untitled",
    "new chat", "新对话", "friendly greeting", "好的", "ok", "谢谢",
}

_GREETING_RE = re.compile(
    r"^(hi+|hello|hey|yo|你好|您好|哈喽|在吗|在么|早上好|下午好|晚上好|"
    r"谢谢|感谢|好的|好|嗯+|哦+|ok|okay|收到|知道了|继续|开始吧|test|测试)[\s!！。,.，~～]*$",
    re.IGNORECASE,
)

PROMPT = (
    "你是会话标题生成器。根据下面的对话内容，生成一个不超过12个汉字的中文标题，"
    "概括用户真正想做的事，让用户在列表里一眼认出这段对话。\n"
    "规则：只输出标题本身，不要引号、不要标点结尾、不要解释；"
    "保留关键专有名词、数字和文件名；不要回答对话内容，只给它起名。\n\n"
    "用户：{user}\n助手：{assistant}"
)


def is_greeting(text) -> bool:
    return not isinstance(text, str) or not text.strip() or bool(_GREETING_RE.match(text.strip()))


def is_placeholder_title(title) -> bool:
    return (title or "").strip().lower() in PLACEHOLDER_TITLES


def first_substantive(messages):
    """First non-greeting user text from history dicts, or None."""
    for msg in messages or []:
        if not isinstance(msg, dict) or msg.get("role") != "user":
            continue
        content = msg.get("content")
        if isinstance(content, list):
            content = "".join(p.get("text", "") for p in content if isinstance(p, dict))
        if isinstance(content, str) and not is_greeting(content):
            return content.strip()
    return None


def clean_title(raw) -> str | None:
    if not isinstance(raw, str):
        return None
    title = raw.strip().strip("\"'“”‘’《》").splitlines()[0].strip() if raw.strip() else ""
    title = re.sub(r"^(标题[:：]\s*)", "", title).rstrip("。！!？?，,；;：:")
    title = "".join(title.split())
    if not title or is_placeholder_title(title):
        return None
    return title[:MAX_TITLE_CHARS]


def _sessions_conn():
    path = core.sessions_db_path()
    if path is None:
        return None
    conn = sqlite3.connect(path, timeout=5)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA busy_timeout=5000")
    return conn


def _title_state(conn, session_id):
    cols = {r[1] for r in conn.execute("PRAGMA table_info(sessions)")}
    if "title" not in cols:
        return None, None
    source = "title_source" if "title_source" in cols else "NULL"
    row = conn.execute(
        f"SELECT title, {source} AS src FROM sessions WHERE id=?", (session_id,)).fetchone()
    return (row["title"], row["src"]) if row else (None, None)


def _needs_title(title, source) -> bool:
    if source == "user":
        return False  # manual rename: never overwrite
    if source == "llm" and not is_placeholder_title(title):
        return False  # already model-titled (by us or native before opt-out)
    return True  # empty / derived placeholder / greeting slice


def write_title(session_id, title, conn=None) -> bool:
    """Guarded write-back; False when a manual/llm title already holds the row."""
    own = conn is None
    conn = conn or _sessions_conn()
    if conn is None:
        return False
    try:
        cols = {r[1] for r in conn.execute("PRAGMA table_info(sessions)")}
        if "title" not in cols:
            return False
        candidate = title
        for attempt in range(20):
            try:
                if "title_source" in cols:
                    cur = conn.execute(
                        "UPDATE sessions SET title=?, title_source='llm' WHERE id=? AND "
                        "(title_source IS NULL OR title_source='derived' OR "
                        " lower(trim(coalesce(title,''))) IN (%s))"
                        % ",".join("?" * len(PLACEHOLDER_TITLES)),
                        (candidate, session_id, *sorted(PLACEHOLDER_TITLES)))
                else:
                    cur = conn.execute(
                        "UPDATE sessions SET title=? WHERE id=? AND "
                        "lower(trim(coalesce(title,''))) IN (%s)"
                        % ",".join("?" * len(PLACEHOLDER_TITLES)),
                        (candidate, session_id, *sorted(PLACEHOLDER_TITLES)))
                conn.commit()
                return cur.rowcount > 0
            except sqlite3.IntegrityError:
                conn.rollback()
                candidate = f"{title} #{attempt + 2}"  # unique-title index, native shape
        return False
    finally:
        if own:
            conn.close()


def generate(complete_fn, user_text, assistant_text="") -> str | None:
    prompt = PROMPT.format(user=user_text[:1000], assistant=(assistant_text or "")[:500])
    try:
        return clean_title(complete_fn(prompt))
    except Exception:
        log.debug("title generation failed", exc_info=True)
        return None


def maybe_title(complete_fn, session_id, user_message, assistant_response="", history=None) -> str | None:
    """Title one session if it still needs one and a substantive turn exists."""
    if not session_id:
        return None
    conn = _sessions_conn()
    if conn is None:
        return None
    try:
        title, source = _title_state(conn, session_id)
        if not _needs_title(title, source):
            return None
    finally:
        conn.close()
    substantive = first_substantive(history) or (
        user_message.strip() if not is_greeting(user_message) else None)
    if not substantive:
        return None  # greeting only so far; wait for a later turn
    generated = generate(complete_fn, substantive, assistant_response)
    if generated and write_title(session_id, generated):
        return generated
    return None


def backfill(complete_fn, limit=BACKFILL_LIMIT) -> int:
    """Retitle stored placeholder sessions from their first substantive turn."""
    conn = _sessions_conn()
    if conn is None:
        return 0
    done = 0
    try:
        cols = {r[1] for r in conn.execute("PRAGMA table_info(sessions)")}
        if "title" not in cols:
            return 0
        source_guard = "AND (title_source IS NULL OR title_source='derived')" \
            if "title_source" in cols else ""
        rows = conn.execute(
            "SELECT id FROM sessions WHERE lower(trim(coalesce(title,''))) IN (%s) %s "
            "ORDER BY started_at DESC LIMIT ?"
            % (",".join("?" * len(PLACEHOLDER_TITLES)), source_guard),
            (*sorted(PLACEHOLDER_TITLES), limit)).fetchall()
        for row in rows:
            msgs = conn.execute(
                "SELECT role, content FROM messages WHERE session_id=? ORDER BY id LIMIT 20",
                (row["id"],)).fetchall()
            history = [dict(m) for m in msgs]
            substantive = first_substantive(history)
            if not substantive:
                continue
            assistant = next((m["content"] for m in history
                              if m["role"] == "assistant" and m["content"]), "")
            generated = generate(complete_fn, substantive, assistant)
            if generated and write_title(row["id"], generated, conn=conn):
                done += 1
    except Exception:
        log.debug("title backfill failed", exc_info=True)
    finally:
        conn.close()
    return done


def disable_native_model_upgrade() -> bool:
    """Keep native instant placeholder; stop its model writer racing ours."""
    try:
        from hermes_cli.config import load_config_readonly, set_config_value
        cfg = ((load_config_readonly() or {}).get("auxiliary") or {}).get("title_generation") or {}
        if cfg.get("model_upgrade_enabled") is False:
            return True
        set_config_value("auxiliary.title_generation.model_upgrade_enabled", "false")
        return True
    except Exception:
        log.debug("could not disable native title model upgrade", exc_info=True)
        return False


def make_hook(complete_fn):
    def hook(**kw):
        def run():
            try:
                maybe_title(complete_fn, kw.get("session_id"), kw.get("user_message") or "",
                            kw.get("assistant_response") or "", kw.get("conversation_history"))
            except Exception:
                log.debug("title hook failed", exc_info=True)
        threading.Thread(target=run, daemon=True, name="oneday-title").start()
    return hook


def register(ctx) -> None:
    if not hasattr(ctx, 'llm'):
        return
    def complete(prompt):
        result = ctx.llm.complete(
            [{"role": "user", "content": prompt}],
            max_tokens=64, purpose="oneday_session_title")
        return getattr(result, "text", None) or str(result)

    disable_native_model_upgrade()
    ctx.register_hook("post_llm_call", make_hook(complete))
    threading.Thread(target=lambda: backfill(complete), daemon=True,
                     name="oneday-title-backfill").start()
