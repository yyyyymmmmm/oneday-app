import os, sqlite3, sys, tempfile, unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from oneday import title_hook


class TitleHookTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db = Path(self.tmp.name) / "state.db"
        os.environ["ONEDAY_SESSIONS_DB"] = str(self.db)
        conn = sqlite3.connect(self.db)
        conn.executescript("""
        CREATE TABLE sessions(id TEXT PRIMARY KEY, title TEXT, title_source TEXT, started_at REAL);
        CREATE UNIQUE INDEX idx_sessions_title_unique ON sessions(title) WHERE title IS NOT NULL;
        CREATE TABLE messages(id INTEGER PRIMARY KEY, session_id TEXT, role TEXT, content TEXT);
        INSERT INTO sessions VALUES('s1','你好','derived',1);
        INSERT INTO sessions VALUES('s2','我的手动名','user',2);
        INSERT INTO sessions VALUES('s3','Hi','derived',3);
        INSERT INTO sessions VALUES('s4',NULL,NULL,4);
        INSERT INTO messages(session_id,role,content) VALUES
          ('s3','user','Hi'),('s3','assistant','你好'),('s3','user','帮我修登录按钮的闪退'),
          ('s4','user','未命名的问题是部署包怎么装插件');
        """)
        conn.commit(); conn.close()
        self.calls = []
        self.complete = lambda prompt: self.calls.append(prompt) or "修复登录闪退问题的方法说明"

    def tearDown(self):
        os.environ.pop("ONEDAY_SESSIONS_DB", None)
        self.tmp.cleanup()

    def title(self, sid):
        conn = sqlite3.connect(self.db)
        row = conn.execute("SELECT title,title_source FROM sessions WHERE id=?", (sid,)).fetchone()
        conn.close(); return row

    def test_greeting_turn_waits_then_substantive_titles(self):
        self.assertIsNone(title_hook.maybe_title(self.complete, "s1", "你好", "你好呀", []))
        self.assertEqual(self.calls, [])
        out = title_hook.maybe_title(
            self.complete, "s1", "帮我看看部署包插件安装失败", "好的",
            [{"role": "user", "content": "你好"},
             {"role": "user", "content": "帮我看看部署包插件安装失败"}])
        self.assertLessEqual(len(out), 12)
        self.assertEqual(self.title("s1"), (out, "llm"))
        # second turn: already llm-titled, no new model call
        n = len(self.calls)
        self.assertIsNone(title_hook.maybe_title(self.complete, "s1", "再问一个", "", []))
        self.assertEqual(len(self.calls), n)

    def test_manual_rename_never_overwritten(self):
        self.assertIsNone(title_hook.maybe_title(self.complete, "s2", "实质问题在这里", "", []))
        self.assertFalse(title_hook.write_title("s2", "新标题"))
        self.assertEqual(self.title("s2"), ("我的手动名", "user"))

    def test_backfill_placeholders(self):
        done = title_hook.backfill(self.complete)
        self.assertEqual(done, 2)  # s3 Hi + s4 untitled; s1 has no stored messages, s2 manual
        self.assertEqual(self.title("s3")[1], "llm")
        self.assertEqual(self.title("s4")[1], "llm")
        self.assertEqual(self.title("s2"), ("我的手动名", "user"))

    def test_clean_title_caps_and_rejects_placeholder(self):
        self.assertEqual(title_hook.clean_title("标题：部署包插件安装失败排查。"), "部署包插件安装失败排查")
        self.assertIsNone(title_hook.clean_title("你好"))


if __name__ == "__main__":
    unittest.main()
