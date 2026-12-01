"""Invented AI Coding Daily feed and metadata; no provider requests."""
import copy
import json
from datetime import datetime, timezone

import pytest

from test_fetch import Opener, Response, http_error
from test_source_fc import HtmlResponse

PROJECTS = [
    {'name': '  1- LARAVEL   Code Quality ', 'counts_toward_total': True, 'is_edge_case_testing': False},
    {'name': 'React-TS Code Quality', 'counts_toward_total': True, 'is_edge_case_testing': False},
    {'name': 'Bug Finding Test', 'counts_toward_total': True, 'is_edge_case_testing': False},
    {'name': 'Python Code Quality', 'counts_toward_total': True, 'is_edge_case_testing': False},
    {'name': 'Edge One', 'counts_toward_total': True, 'is_edge_case_testing': True},
    {'name': 'Edge Two', 'counts_toward_total': True, 'is_edge_case_testing': True},
    {'name': '  7- New   Project ', 'counts_toward_total': True, 'is_edge_case_testing': False},
    {'name': 'Provisional', 'counts_toward_total': False, 'is_edge_case_testing': False},
]

def row(name='Example (Tag) (High)', harness='Harness One', **changes):
    result = {'model': name, 'url': '/invented', 'harness': harness, 'total_score': 42.5,
              'project_scores': dict(zip((p['name'] for p in PROJECTS), [11, 12, 13, 14, 4, 5, 16, 99])),
              'edge_case_score': 15, 'avg_cost_per_prompt': 1.25, 'avg_time_seconds': 65,
              'last_tested_on': '2024-03-02', 'consistency_penalty': 2.5}
    result.update(changes)
    return result

def feed(rows=None, projects=None):
    if rows is None:
        rows = [row(), row('Example (Tag) (Low)', avg_cost_per_prompt=None, avg_time_seconds=30),
                row(harness='Harness Two'), row('Other')]
        rows[1]['project_scores'][PROJECTS[0]['name']] = 10
    return {'rows': rows, 'projects': copy.deepcopy(PROJECTS if projects is None else projects),
            'total_rows': len(rows), 'returned_rows': len(rows)}

def envelope(data=None):
    return {'jsonrpc': '2.0', 'id': 1, 'result': {'structuredContent': feed() if data is None else data}}

AICD_ENVELOPE = envelope()
AICD_PAGE = ('<p>Last update: <b>March 3rd, 2024</b> (invented)</p><table><tr>'
             '<th>Total points (max 900)</th><th>Laravel Code Quality (max 100)</th>'
             '<th>React-TS Code Quality (max 110)</th><th>Bug Finding Test (max 120)</th>'
             '<th>Python Code Quality (max 130)</th><th>Edge-case Testing (4 projects, max 140)</th>'
             '<th>New Project (max 150)</th></tr></table>')
EXPECTED_SCORES = dict(total=42.5, laravel=11, react_ts=12, bug_finding=13, python=14, edge_cases=15, new_project=16)
EXPECTED_MAXIMA = dict(total=900, laravel=100, react_ts=110, bug_finding=120, python=130, edge_cases=140, new_project=150)

def aicd_result(ml, data=None, page=AICD_PAGE, newest=None):
    return ml.fetch_ai_coding_daily(newest, open_url=Opener([Response(envelope(data)), HtmlResponse(page)]))

def test_aicd_parses_rows(ml):
    result = aicd_result(ml)
    rows = ml.classify_ai_coding_daily(result['models'])
    assert len(rows) == 4
    assert rows[0]['scores'] == EXPECTED_SCORES
    assert rows[0]['axes'] == {'cost': 1.25, 'time': 65}
    assert rows[0]['extras'] == {'penalty': -2.5, 'tested': '2024-03-02'}
    assert rows[1]['axes'] == {'cost': None, 'time': 30}
    assert result['index_maxima'] == EXPECTED_MAXIMA

def test_aicd_published(ml):
    assert aicd_result(ml)['published'] == {'date': '2024-03-03', 'note': 'invented'}

def test_aicd_blank_category_scores_are_missing(ml):
    partial = row(project_scores={PROJECTS[1]['name']: None, PROJECTS[2]['name']: 0})
    scores = aicd_result(ml, feed([partial]))['models'][0]['scores']
    assert scores == dict(total=42.5, laravel=None, react_ts=None, bug_finding=0, python=None, edge_cases=15, new_project=None)

def test_aicd_two_harnesses_are_two_families(ml):
    rows = ml.classify_ai_coding_daily(aicd_result(ml)['models'])
    assert rows[0]['family_key'] != rows[2]['family_key']
    assert rows[0]['id'] != rows[2]['id']

def test_aicd_two_groups_keep_effort(ml):
    row0 = ml.classify_ai_coding_daily(aicd_result(ml)['models'])[0]
    assert (row0['family'], row0['rung'], row0['maker']) == ('Example (Tag)', 'high', 'Harness One')

def test_aicd_notice_counts_missing_costs(ml):
    rows = ml.classify_ai_coding_daily(aicd_result(ml)['models'])
    assert '1 configurations have no cost per prompt' in ml.SOURCE_SPECS['aicd']['notice'](rows)

def test_aicd_maxima_survive_offline_build(ml, tmp_path):
    opener = Opener([Response(AICD_ENVELOPE), HtmlResponse(AICD_PAGE)])
    result = ml.fetch_ai_coding_daily(open_url=opener)
    assert len(opener.requests) == 2
    request, page = opener.requests
    assert request.full_url == ml.AICD_FEED_URL and request.get_method() == 'POST'
    assert request.get_header('Content-type') == 'application/json'
    assert request.get_header('Accept') == 'application/json, text/event-stream'
    assert all(r.get_header('User-agent') == ml.USER_AGENT for r in opener.requests)
    assert json.loads(request.data) == {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/call', 'params': {'name': 'query-leaderboard', 'arguments': {'limit': 200, 'include_older_models': True, 'include_project_scores': True}}}
    assert page.full_url == ml.AICD_URL and page.get_method() == 'GET'
    path = ml.save_snapshot(tmp_path, result, datetime.now(timezone.utc), source='aicd')
    saved = ml.read_snapshot(path, 'aicd')
    payload = ml.build_payload({'aicd': (saved, None)}, ml.DEFAULT_CONFIG)
    assert {i['key']: i['max'] for i in payload['sources']['aicd']['indexes']} == EXPECTED_MAXIMA
    output = tmp_path / 'offline.html'
    ml.build_page(tmp_path, output)
    assert '"max":140' in output.read_text()

def test_aicd_hidden_text_is_excluded(ml):
    page = AICD_PAGE.replace('Total points (max 900)', 'Total<script>ignored</script><style>ignored</style> points (max 900)')
    assert aicd_result(ml, page=page)['index_maxima'] == EXPECTED_MAXIMA

def test_aicd_header_tooltip_is_excluded(ml):
    page = AICD_PAGE.replace('Total points (max 900)', 'Total <span role="tooltip">ignored <b>nested</b></span> points (max 900)')
    assert aicd_result(ml, page=page)['index_maxima'] == EXPECTED_MAXIMA

def test_aicd_text_after_a_tooltip_still_counts(ml):
    page = AICD_PAGE.replace('Total points (max 900)', 'Total <span role="tooltip">ignored</span><b>points</b> (max 900)')
    assert aicd_result(ml, page=page)['index_maxima']['total'] == 900

@pytest.mark.parametrize('field,bad', [('model', ''), ('url', None), ('harness', 3), ('total_score', True), ('total_score', -1), ('total_score', float('inf')), ('avg_cost_per_prompt', -1), ('avg_time_seconds', 1.5), ('last_tested_on', '2024-02-30'), ('consistency_penalty', -1), ('project_scores', [])])
def test_aicd_rejects_invalid_fields(ml, field, bad):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([row(**{field: bad})]))

@pytest.mark.parametrize('field', ['model', 'url', 'harness', 'total_score', 'avg_cost_per_prompt', 'avg_time_seconds', 'last_tested_on', 'consistency_penalty'])
def test_aicd_requires_fields(ml, field):
    item = row()
    del item[field]
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([item]))

def test_aicd_rejects_invalid_scores(ml):
    item = row()
    item['project_scores'][PROJECTS[0]['name']] = 'bad'
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([item]))

def test_aicd_no_rows_is_an_error(ml):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([]))

@pytest.mark.parametrize('mutate', [lambda f: f.update(total_rows=2), lambda f: f.update(returned_rows=True), lambda f: f.update(projects={}), lambda f: f['projects'][0].update(name='  '), lambda f: f['projects'][0].update(counts_toward_total=1), lambda f: f['projects'].append(copy.deepcopy(f['projects'][0])), lambda f: f.update(rows=[None])])
def test_aicd_rejects_malformed_feed(ml, mutate):
    data = feed([row()]); mutate(data)
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, data)

@pytest.mark.parametrize('response', [{'jsonrpc': '2.0', 'id': 1}, {'jsonrpc': '2.0', 'id': 1, 'result': {}, 'error': None}, {'jsonrpc': '2.0', 'id': True, 'result': {}}, {'jsonrpc': '2.0', 'id': 1, 'error': {}}, {'jsonrpc': '2.0', 'id': 1, 'result': {'content': [{'type': 'text'}], 'structuredContent': feed()}}])
def test_aicd_rejects_malformed_envelopes(ml, response):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response(response)]))

@pytest.mark.parametrize('error', [{'code': -1, 'message': 'invented failure'}, {'code': -1, 'message': ''}])
def test_aicd_rpc_errors(ml, error):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response({'jsonrpc': '2.0', 'id': 1, 'error': error})]))

@pytest.mark.parametrize('content', [[], [{'type': 'text', 'text': 'invented failure'}]])
def test_aicd_tool_errors(ml, content):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response({'jsonrpc': '2.0', 'id': 1, 'result': {'isError': True, 'content': content}})]))

def test_aicd_sse_response(ml):
    response = Response(None, {'Content-Type': 'Text/Event-Stream; charset=utf-8'})
    response._body = ('data: {"id":2}\r\n\r\ndata: ' + json.dumps(AICD_ENVELOPE) + '\r\n\r\n').encode()
    result = ml.fetch_ai_coding_daily(open_url=Opener([response, HtmlResponse(AICD_PAGE)]))
    assert result['index_maxima'] == EXPECTED_MAXIMA

def test_aicd_page_failure_uses_matching_snapshot(ml, capsys):
    old = aicd_result(ml)
    result = ml.fetch_ai_coding_daily(old, open_url=Opener([Response(AICD_ENVELOPE), http_error(500)]))
    assert result['index_maxima'] == EXPECTED_MAXIMA and 'published' not in result
    assert 'AI Coding Daily' in capsys.readouterr().err

def test_aicd_page_without_total_clears_publication(ml):
    result = aicd_result(ml, page='<p>No metadata</p>')
    assert result['index_maxima'] == {} and result['published'] is None

def test_aicd_overlong_maximum_preserves_publication(ml):
    result = aicd_result(ml, page=AICD_PAGE.replace('900', '9' * 5000))
    assert result['index_maxima'] == {} and result['published']['date'] == '2024-03-03'

def test_aicd_category_enters_payload_when_scored(ml):
    item = row(project_scores={PROJECTS[6]['name']: 0}, edge_case_score=None)
    result = aicd_result(ml, feed([item]))
    payload = ml.build_payload({'aicd': (result, None)}, ml.DEFAULT_CONFIG)
    indexes = {i['key']: i for i in payload['sources']['aicd']['indexes']}
    assert 'new_project' in indexes and indexes['new_project']['max'] == 150
    assert 'laravel' not in indexes and 'edge_cases' not in indexes

def test_aicd_category_normalization_and_edge_order(ml):
    result = aicd_result(ml)
    assert [c['key'] for c in result['categories']] == ['laravel', 'react_ts', 'bug_finding', 'python', 'edge_cases', 'new_project']
    assert result['categories'][0]['project'] == PROJECTS[0]['name']
    assert result['categories'][4]['project'] is None
    assert result['categories'][5]['label'] == 'New Project'

def test_aicd_no_counted_categories(ml):
    projects = [dict(PROJECTS[0], counts_toward_total=False)]
    result = aicd_result(ml, feed([row()], projects))
    assert result['categories'] == [] and result['models'][0]['scores'] == {'total': 42.5}

@pytest.mark.parametrize('name', ['total', '!!!', '2-  '])
def test_aicd_rejects_reserved_or_empty_project_key(ml, name):
    project = dict(PROJECTS[0], name=name)
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([row()], [project]))

def test_aicd_duplicate_classified_id(ml):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([row(), row()]))

def test_aicd_sse_missing_request_id(ml):
    response = Response(None, {'Content-Type': 'text/event-stream'})
    response._body = b'data: {"id": 2}\n\n'
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        ml.fetch_ai_coding_daily(open_url=Opener([response]))

def test_aicd_invalid_utf8(ml):
    response = Response(None); response._body = b'\xff'
    with pytest.raises(ml.FetchError, match='invalid UTF-8'):
        ml.fetch_ai_coding_daily(open_url=Opener([response]))

def test_aicd_conflicting_maxima(ml):
    second = '<table><tr><th>Total points (max 901)</th></tr></table>'
    assert aicd_result(ml, page=AICD_PAGE + second)['index_maxima'] == {}
    second = '<table><tr><th>Total points (max 900)</th><th>Laravel Code Quality (max 101)</th></tr></table>'
    maxima = aicd_result(ml, page=AICD_PAGE + second)['index_maxima']
    assert maxima['total'] == 900 and 'laravel' not in maxima

def test_aicd_failed_metadata_rejects_mismatched_old_categories(ml):
    old = aicd_result(ml)
    old['categories'] = []
    result = ml.fetch_ai_coding_daily(old, open_url=Opener([Response(AICD_ENVELOPE), http_error(500)]))
    assert result['index_maxima'] == {}

def test_aicd_unexpected_metadata_error_propagates(ml):
    with pytest.raises(AssertionError, match='synthetic'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response(AICD_ENVELOPE), AssertionError('synthetic')]))

@pytest.mark.parametrize('body', [b'{', b'null'])
def test_aicd_invalid_json_response(ml, body):
    response = Response(None); response._body = body
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        ml.fetch_ai_coding_daily(open_url=Opener([response]))

@pytest.mark.parametrize('result', [{'isError': 'false'}, {'content': {}}, {'content': [None]}, {'content': [{'type': 1}]}, {'structuredContent': None}])
def test_aicd_invalid_result_shapes(ml, result):
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response({'jsonrpc': '2.0', 'id': 1, 'result': result})]))

def test_aicd_sse_multiline_data(ml):
    serialized = json.dumps(AICD_ENVELOPE)
    prefix, suffix = serialized.split('"result":', 1)
    response = Response(None, {'Content-Type': 'text/event-stream'})
    response._body = ('data: ' + prefix + '\rdata: "result":' + suffix + '\r\r').encode()
    assert ml.fetch_ai_coding_daily(open_url=Opener([response, HtmlResponse(AICD_PAGE)]))['models']

def test_aicd_invalid_page_date_omits_published(ml):
    result = aicd_result(ml, page=AICD_PAGE.replace('March 3rd', 'February 30th'))
    assert 'published' not in result and result['index_maxima'] == EXPECTED_MAXIMA

def test_aicd_zero_values_and_unknown_harness(ml):
    item = row(harness='  ', avg_cost_per_prompt=0, avg_time_seconds=0, consistency_penalty=0)
    result = aicd_result(ml, feed([item]))['models'][0]
    assert (result['harness'], result['cost'], result['time'], result['penalty']) == ('Unknown harness', None, None, 0.0)

def test_aicd_publication_clear_and_carry_through_snapshots(ml, tmp_path):
    from datetime import timedelta
    now = datetime(2024, 3, 4, tzinfo=timezone.utc)
    first = aicd_result(ml)
    path = ml.save_snapshot(tmp_path, first, now, 'aicd')
    assert ml.read_snapshot(path, 'aicd')['published']['date'] == '2024-03-03'
    unavailable = ml.fetch_ai_coding_daily(first, open_url=Opener([Response(AICD_ENVELOPE), http_error(500)]))
    path = ml.save_snapshot(tmp_path, unavailable, now + timedelta(seconds=1), 'aicd')
    assert ml.read_snapshot(path, 'aicd')['published']['date'] == '2024-03-03'
    cleared = aicd_result(ml, page='<table><tr><th>Total points (max 900)</th></tr></table>')
    path = ml.save_snapshot(tmp_path, cleared, now + timedelta(seconds=2), 'aicd')
    assert ml.read_snapshot(path, 'aicd')['published'] is None

def test_aicd_duplicate_id_error_identifies_model(ml):
    with pytest.raises(ml.FetchError, match='Example'):
        aicd_result(ml, feed([row(), row()]))

def test_aicd_edge_aggregate_key_collision_is_rejected(ml):
    projects = [dict(PROJECTS[0], name='edge cases'), PROJECTS[4]]
    with pytest.raises(ml.FetchError, match='AI Coding Daily'):
        aicd_result(ml, feed([row()], projects))

def test_aicd_metadata_ignores_uncounted_legacy_categories(ml):
    result = aicd_result(ml, feed([row()], [dict(PROJECTS[0], counts_toward_total=False)]))
    assert result['index_maxima'] == {'total': 900}

def test_aicd_nested_tables_preserve_outer_header(ml):
    page = '<table><tr><th>Total points (max 900)<table><tr><th>Unrelated</th></tr></table></th></tr></table>'
    assert aicd_result(ml, page=page)['index_maxima']['total'] == 900

def test_feed_builder_does_not_mutate_supplied_rows():
    rows = [row(), row(), row(), None]
    original = copy.deepcopy(rows)
    assert feed(rows)['rows'] == original
    assert rows == original

@pytest.mark.parametrize('media', ['application/json', 'text/event-stream'])
@pytest.mark.parametrize('constant', ['NaN', 'Infinity', '-Infinity'])
def test_aicd_rejects_non_json_constants_in_ignored_fields(ml, media, constant):
    body = json.dumps(AICD_ENVELOPE)[:-1] + ', "ignored": ' + constant + '}'
    response = Response(None, {'Content-Type': media})
    response._body = (('data: ' + body + '\n\n') if media == 'text/event-stream' else body).encode()
    with pytest.raises(ml.FetchError, match='AI Coding Daily.*JSON'):
        ml.fetch_ai_coding_daily(open_url=Opener([response, HtmlResponse(AICD_PAGE)]))

@pytest.mark.parametrize('media', ['application/json', 'text/event-stream'])
def test_aicd_deep_json_reports_fetch_error(ml, media, monkeypatch):
    def exhausted_decoder(*args, **kwargs):
        raise RecursionError("synthetic decoder limit")
    monkeypatch.setattr(ml.json, 'loads', exhausted_decoder)
    body = '{}'
    response = Response(None, {'Content-Type': media})
    response._body = (('data: ' + body + '\n\n') if media == 'text/event-stream' else body).encode()
    with pytest.raises(ml.FetchError, match='AI Coding Daily.*JSON'):
        ml.fetch_ai_coding_daily(open_url=Opener([response]))

def test_aicd_stray_table_close_keeps_metadata(ml):
    result = aicd_result(ml, page='</table>' + AICD_PAGE + '</table>')
    assert result['index_maxima'] == EXPECTED_MAXIMA

def test_aicd_omitted_header_end_tags(ml):
    page = '<table><tr><th>Total points (max 900)<th>Laravel Code Quality (max 100)</tr></table>'
    result = aicd_result(ml, page=page)
    assert result['index_maxima'] == {'total': 900, 'laravel': 100}

def test_aicd_error_messages_and_tool_cap(ml):
    reply = {'jsonrpc': '2.0', 'id': 1, 'error': {'code': -1, 'message': 'provider detail'}}
    with pytest.raises(ml.FetchError, match='AI Coding Daily: provider detail'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response(reply)]))
    reply['error']['message'] = ' '
    with pytest.raises(ml.FetchError, match='AI Coding Daily: feed request failed'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response(reply)]))
    reply = {'jsonrpc': '2.0', 'id': 1, 'result': {'isError': True, 'content': [{'type': 'text', 'text': 'x' * 200}]}}
    with pytest.raises(ml.FetchError) as error:
        ml.fetch_ai_coding_daily(open_url=Opener([Response(reply)]))
    assert str(error.value) == 'AI Coding Daily: ' + 'x' * 160
    reply['result']['content'] = []
    with pytest.raises(ml.FetchError, match='AI Coding Daily: feed request failed'):
        ml.fetch_ai_coding_daily(open_url=Opener([Response(reply)]))

def test_aicd_invalid_utf8_page_carries_metadata(ml, tmp_path):
    from datetime import timedelta
    now = datetime(2024, 3, 4, tzinfo=timezone.utc)
    first = aicd_result(ml)
    ml.save_snapshot(tmp_path, first, now, 'aicd')
    page = HtmlResponse(''); page._body = b'\xff'
    result = ml.fetch_ai_coding_daily(first, open_url=Opener([Response(AICD_ENVELOPE), page]))
    assert result['index_maxima'] == EXPECTED_MAXIMA and 'published' not in result
    path = ml.save_snapshot(tmp_path, result, now + timedelta(seconds=1), 'aicd')
    assert ml.read_snapshot(path, 'aicd')['published'] == first['published']
