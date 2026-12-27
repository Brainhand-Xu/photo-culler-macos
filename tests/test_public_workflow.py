"""Only generated test files are used. No PhotoKit or Finder interaction."""
import os
from pathlib import Path
import tempfile
from unittest import TestCase, mock

import server
from culler import actions, project


class PublicWorkflowTests(TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        self.root = base / 'source'
        self.root.mkdir()
        self.dest = base / 'dest'
        self.dest.mkdir()
        for i in range(3):
            (self.root / f'{i}.JPG').write_bytes(b'original')
        for patch in [
            mock.patch.multiple(server, session=server.Session(), runner=actions.ActionRunner()),
            mock.patch.object(project, 'PROJECT_DIR', str(base / 'projects')),
            mock.patch.object(server.HIST, 'HISTORY_PATH', str(base / 'history.json')),
            mock.patch.multiple(server.C, CONFIG_DIR=str(base), CONFIG_PATH=str(base / 'config.json')),
        ]:
            patch.start()
            self.addCleanup(patch.stop)
        self.handler = object.__new__(server.Handler)
        self.handler._json = lambda data, code=200: data
        self.handler._err = lambda message, code=400: {"ok": False, "error": str(message)}
        self.post = self.handler._api_post
        server.session.load(str(self.root))
        self.a, self.b, self.c = server.session.items
        self.ids = [it['id'] for it in server.session.items]
        self.file = self.root / '0.JPG'

    def replace(self):
        tmp = self.root / 'new.tmp'
        tmp.write_bytes(b'new copy')
        os.replace(tmp, self.file)

    def mark(self):
        self.post('/api/action', dict(id=self.a['id'], op='trash', scope='both'))

    def confirm(self, mode):
        return self.post('/api/trash/confirm', dict(confirm='删除', expect_files=1,
                         mode=mode, expect_root=str(self.root)))

    def assign(self):
        self.a['assign'] = {'preset': 'A', 'moves': [['jpg', str(self.dest)]]}
        server.session.sync(self.a)

    def test_replacement_cannot_be_deleted_even_with_unchanged_size(self):
        self.mark()
        self.replace()
        self.assertFalse(self.confirm('permanent')['ok'])
        self.assertEqual(self.file.read_bytes(), b'new copy')
        server.session.load(str(self.root))
        self.assertEqual(server.session.trash_plan()[1]['files'], 0)

    def test_replacement_cannot_be_moved(self):
        self.assign()
        self.replace()
        res = self.post('/api/save', {})
        self.assertEqual(res['saved'], 0)
        self.assertTrue(res['failed'])
        self.assertEqual(self.file.read_bytes(), b'new copy')
        server.session.load(str(self.root))
        self.assertFalse(server.session.items[0].get('assign'))

    def test_trash_failure_never_falls_back_to_permanent(self):
        self.mark()
        with mock.patch.object(actions.subprocess, 'run', return_value=mock.Mock(returncode=1)):
            result = self.confirm('trash')
        self.assertEqual(result['removed'], 0)
        self.assertEqual(result['failed'][0]['stem'], '0')
        self.assertTrue(self.file.exists())
        self.assertEqual(server.session.trash_plan()[1]['files'], 1)

    def test_successful_trash_is_not_reclaimed_space(self):
        self.mark()
        def simulated_trash(args, **kwargs):
            Path(args[1]).rename(self.dest / 'trashed')
            return mock.Mock(returncode=0)
        with mock.patch.object(actions.subprocess, 'run', side_effect=simulated_trash):
            res = self.confirm('trash')
        self.assertEqual(res['removed'], 1)
        self.assertEqual(res['bytes'], 0)
        self.assertEqual((self.dest / 'trashed').read_bytes(), b'original')

    def queue(self):
        server.session.project.similar = [self.ids]
        return self.post('/api/inspect/queue', dict(ids=self.ids[1:], best=self.ids[0],
                         scope='both', expect_root=str(self.root)))

    def test_inspection_bulk_undo_restores_both(self):
        result = self.queue()
        self.assertEqual(result['groups'], 2)
        self.assertFalse(self.a['trash'])
        self.assertTrue(self.b['trash'] and self.c['trash'])
        self.post('/api/log/undo', {'event_id': result['event_id']})
        self.assertEqual(server.session.trash_plan()[1]['files'], 0)

    def test_invalid_recommendation_stops_whole_batch(self):
        self.mark()
        with self.assertRaises(actions.ActionError):
            self.queue()
        self.assertFalse(self.b['trash'] or self.c['trash'])

    def test_inspection_preserves_human_decisions(self):
        for state in [dict(kept=True), dict(photo_albums=[{'id':'a'}]), dict(photo_fav=True),
                      dict(photo_meta={'is_favorite':True}), dict(photo_meta={'albums':['a']}),
                      dict(assign={'moves':[['jpg','dest']]})]:
            with self.subTest(state=state), mock.patch.dict(self.c, state):
                with self.assertRaises(actions.ActionError):
                    self.queue()
                self.assertFalse(self.b['trash'] or self.c['trash'])

    def test_session_requires_header_even_for_previews(self):
        h = self.handler
        h.headers = {'Host':'127.0.0.1:1234'}
        h.command, h.path = 'GET', '/api/state'
        self.assertFalse(h._authed({'t':[server.TOKEN]}))
        h.path = '/api/preview'
        self.assertFalse(h._authed({'t':[server.TOKEN]}))
        h.headers["X-Token"] = server.TOKEN
        self.assertTrue(h._authed({}))
        h.headers.pop("X-Token")
        h.command, h.path = 'POST', '/api/trash/confirm'
        self.assertFalse(h._authed({'t':[server.TOKEN]}))

    def test_substituted_queue_with_same_count_is_rejected(self):
        self.mark()
        revision = self.handler._api_get("/api/trash", {})["revision"]
        self.post("/api/action", dict(op="untrash", id=self.a["id"]))
        self.post("/api/action", dict(op="trash", id=self.b["id"], scope="both"))
        self.handler.path = "/api/trash/confirm"
        self.handler.headers = {"Host": "127.0.0.1", "X-Token": server.TOKEN}
        self.handler._body = lambda: dict(mode="permanent", expect_root=str(self.root),
                                          confirm="删除", expect_files=1, revision=revision)
        self.assertFalse(self.handler.do_POST()["ok"])
        self.assertEqual(len(list(self.root.glob("*.JPG"))), 3)
