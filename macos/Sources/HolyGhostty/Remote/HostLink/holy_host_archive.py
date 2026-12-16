import json
import math
import os
import sqlite3
import struct
import sys
import urllib.parse

SESSION_COLUMNS = """
s.id, s.harness, s.raw_path, s.project_path, s.project_name, s.title,
s.first_prompt_preview, s.last_prompt_preview, s.last_response_preview,
s.timestamp, s.timestamp_end, s.is_child, s.child_type, s.parent_id, s.model,
s.tool_calls_json, s.tokens_used, s.summary, s.content_hash, s.extra_json,
s.resume_command, s.message_count, s.turn_count, s.file_mtime, s.indexed_at,
s.auto_tags_json
"""

def blank_page():
    return {
        "total": 0,
        "sessions": [],
        "messages": [],
        "annotations": [],
        "child_counts": {},
        "matches": {},
        "matching_children": {},
    }

def json_array(value):
    try:
        parsed = json.loads(value or "[]")
        return [str(item) for item in parsed] if isinstance(parsed, list) else []
    except (TypeError, ValueError):
        return []

def json_dictionary(value):
    try:
        parsed = json.loads(value or "{}")
        if not isinstance(parsed, dict):
            return {}
        return {str(key): str(item) for key, item in parsed.items()}
    except (TypeError, ValueError):
        return {}

def session(row):
    return {
        "id": row["id"],
        "harness": row["harness"],
        "raw_path": row["raw_path"],
        "project_path": row["project_path"],
        "project_name": row["project_name"],
        "title": row["title"],
        "first_prompt": row["first_prompt_preview"],
        "last_prompt": row["last_prompt_preview"],
        "last_response": row["last_response_preview"],
        "created_at": row["timestamp"],
        "modified_at": row["timestamp_end"],
        "is_child": bool(row["is_child"]),
        "child_type": row["child_type"],
        "parent_id": row["parent_id"],
        "model": row["model"],
        "tool_calls": json_array(row["tool_calls_json"]),
        "tokens_used": row["tokens_used"],
        "summary": row["summary"],
        "content_hash": row["content_hash"],
        "extra": json_dictionary(row["extra_json"]),
        "resume_command": row["resume_command"],
        "message_count": row["message_count"],
        "turn_count": row["turn_count"],
        "file_m_time": row["file_mtime"],
        "indexed_at": row["indexed_at"],
        "auto_tags": json_array(row["auto_tags_json"]),
    }

def escape_like(value):
    return str(value).replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

def filter_sql(filters):
    filters = filters or {}
    clauses = []
    parameters = []
    harness = filters.get("harness")
    if harness:
        clauses.append("s.harness = ?")
        parameters.append(harness)
    project = filters.get("project")
    if project:
        pattern = "%" + escape_like(project) + "%"
        clauses.append("(s.project_name LIKE ? ESCAPE '\\' COLLATE NOCASE OR s.project_path LIKE ? ESCAPE '\\' COLLATE NOCASE)")
        parameters.extend([pattern, pattern])
    after = filters.get("after")
    if after is not None:
        clauses.append("COALESCE(s.timestamp_end, s.timestamp) >= ?")
        parameters.append(float(after))
    before = filters.get("before")
    if before is not None:
        clauses.append("COALESCE(s.timestamp_end, s.timestamp) <= ?")
        parameters.append(float(before))
    for tag in filters.get("tags") or []:
        clauses.append("s.id IN (SELECT session_id FROM archive_annotations WHERE type = 'tag' AND value = ? COLLATE NOCASE)")
        parameters.append(tag)
    return clauses, parameters

def fetch_session(connection, session_id):
    return connection.execute(
        "SELECT " + SESSION_COLUMNS + " FROM archive_sessions s WHERE s.id = ? LIMIT 1",
        [session_id],
    ).fetchone()

def related_children(connection, parent):
    explicit = connection.execute(
        "SELECT " + SESSION_COLUMNS + " FROM archive_sessions s WHERE s.parent_id = ? "
        "ORDER BY COALESCE(s.timestamp, s.timestamp_end), s.id",
        [parent["id"]],
    ).fetchall()
    if explicit:
        return explicit
    if not parent["project_path"]:
        return []
    window = 24 * 60 * 60 if parent["harness"] == "opencode" else 2 * 60 * 60
    activity = parent["timestamp_end"] if parent["timestamp_end"] is not None else parent["timestamp"]
    return connection.execute(
        "SELECT " + SESSION_COLUMNS + " FROM archive_sessions s "
        "WHERE s.is_child = 1 AND s.harness = ? AND s.project_path = ? "
        "AND ABS(COALESCE(s.timestamp_end, s.timestamp) - ?) < ? "
        "ORDER BY COALESCE(s.timestamp, s.timestamp_end), s.id",
        [parent["harness"], parent["project_path"], activity, window],
    ).fetchall()

def child_counts(connection, parents):
    if not parents:
        return {}
    ids = [row["id"] for row in parents]
    explicit = {}
    for offset in range(0, len(ids), 400):
        batch = ids[offset:offset + 400]
        placeholders = ",".join("?" for _ in batch)
        for parent_id, count in connection.execute(
            "SELECT parent_id, COUNT(*) FROM archive_sessions WHERE parent_id IN (" + placeholders + ") GROUP BY parent_id",
            batch,
        ):
            explicit[parent_id] = int(count)
    has_any_children = connection.execute("SELECT 1 FROM archive_sessions WHERE is_child = 1 LIMIT 1").fetchone() is not None
    counts = {}
    for parent in parents:
        pid = parent["id"]
        if pid in explicit:
            counts[pid] = explicit[pid]
        elif not has_any_children or not parent["project_path"]:
            counts[pid] = 0
        else:
            window = 24 * 60 * 60 if parent["harness"] == "opencode" else 2 * 60 * 60
            activity = parent["timestamp_end"] if parent["timestamp_end"] is not None else parent["timestamp"]
            counts[pid] = int(connection.execute(
                "SELECT COUNT(*) FROM archive_sessions s "
                "WHERE s.is_child = 1 AND s.harness = ? AND s.project_path = ? "
                "AND ABS(COALESCE(s.timestamp_end, s.timestamp) - ?) < ?",
                [parent["harness"], parent["project_path"], activity, window],
            ).fetchone()[0])
    return counts

def find_database(request):
    home = os.path.expanduser("~")
    for bundle in request.get("bundle_identifiers") or []:
        candidate = os.path.join(
            home,
            "Library",
            "Application Support",
            bundle,
            "HolyGhostty",
            "holy-archive.sqlite3",
        )
        if os.path.isfile(candidate):
            return candidate
    raise FileNotFoundError("holy-archive.sqlite3 was not found in a supported Holy container")

def open_database(path, supported_version):
    uri = "file:" + urllib.parse.quote(path, safe="/") + "?mode=ro"
    connection = sqlite3.connect(uri, uri=True, timeout=2.0)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA query_only = ON")
    version = int(connection.execute("PRAGMA user_version").fetchone()[0])
    if version > supported_version:
        connection.close()
        raise RuntimeError(
            "archive schema version %d is newer than this client supports (%d)"
            % (version, supported_version)
        )
    return connection

def parents_page(connection, request):
    page = blank_page()
    clauses, parameters = filter_sql(request.get("filter"))
    clauses.append("s.is_child = 0")
    where = " WHERE " + " AND ".join(clauses)
    page["total"] = int(connection.execute(
        "SELECT COUNT(*) FROM archive_sessions s" + where,
        parameters,
    ).fetchone()[0])
    rows = connection.execute(
        "SELECT " + SESSION_COLUMNS + " FROM archive_sessions s" + where
        + " ORDER BY COALESCE(s.timestamp_end, s.timestamp) DESC, s.id ASC LIMIT ? OFFSET ?",
        parameters + [request["limit"], request["offset"]],
    ).fetchall()
    page["sessions"] = [session(row) for row in rows]
    page["child_counts"] = child_counts(connection, rows)
    return page

def fts_matches(connection, request, clauses, parameters):
    fts_query = request.get("fts_query") or '""'
    if fts_query == '""':
        return {}
    suffix = (" AND " + " AND ".join(clauses)) if clauses else ""
    matches = {}
    message_rows = connection.execute(
        "SELECT s.id, archive_messages_fts.rank, "
        "snippet(archive_messages_fts, 0, '', '', '...', 24) AS snippet "
        "FROM archive_messages_fts "
        "JOIN archive_messages m ON m.rowid = archive_messages_fts.rowid "
        "JOIN archive_sessions s ON s.id = m.session_id "
        "WHERE archive_messages_fts MATCH ?" + suffix
        + " ORDER BY archive_messages_fts.rank LIMIT 1000",
        [fts_query] + parameters,
    ).fetchall()
    for row in message_rows:
        score = 1.0 / (1.0 + abs(float(row[1])))
        if row[0] not in matches or score > matches[row[0]]["raw_score"]:
            matches[row[0]] = {
                "raw_score": score,
                "snippet": row[2],
                "source": "keyword",
            }
    session_rows = connection.execute(
        "SELECT s.id, archive_sessions_fts.rank, "
        "snippet(archive_sessions_fts, -1, '', '', '...', 24) AS snippet "
        "FROM archive_sessions_fts "
        "JOIN archive_sessions s ON s.rowid = archive_sessions_fts.rowid "
        "WHERE archive_sessions_fts MATCH ?" + suffix
        + " ORDER BY archive_sessions_fts.rank LIMIT 1000",
        [fts_query] + parameters,
    ).fetchall()
    for row in session_rows:
        score = 1.0 / (1.0 + abs(float(row[1])))
        if row[0] not in matches or score > matches[row[0]]["raw_score"]:
            matches[row[0]] = {
                "raw_score": score,
                "snippet": row[2],
                "source": "keyword",
            }
    return matches

def like_matches(connection, request, clauses, parameters):
    text = request.get("text") or ""
    pattern = "%" + escape_like(text) + "%"
    search = "(" + " OR ".join([
        "s.first_prompt_preview LIKE ? ESCAPE '\\' COLLATE NOCASE",
        "s.last_prompt_preview LIKE ? ESCAPE '\\' COLLATE NOCASE",
        "s.last_response_preview LIKE ? ESCAPE '\\' COLLATE NOCASE",
        "s.project_name LIKE ? ESCAPE '\\' COLLATE NOCASE",
        "s.auto_tags_json LIKE ? ESCAPE '\\' COLLATE NOCASE",
        "s.id IN (SELECT session_id FROM archive_messages WHERE content LIKE ? ESCAPE '\\' COLLATE NOCASE)",
    ]) + ")"
    where_clauses = list(clauses) + [search]
    rows = connection.execute(
        "SELECT s.id FROM archive_sessions s WHERE " + " AND ".join(where_clauses)
        + " ORDER BY COALESCE(s.timestamp_end, s.timestamp) DESC LIMIT 1000",
        parameters + [pattern] * 6,
    ).fetchall()
    return {
        row[0]: {"raw_score": 1.0, "snippet": text, "source": "keyword"}
        for row in rows
    }

def semantic_matches(connection, request, clauses, parameters):
    query_vector = [float(value) for value in (request.get("semantic_query_vector") or [])]
    if not query_vector:
        return {}
    query_norm = math.sqrt(sum(value * value for value in query_vector))
    if query_norm <= 0:
        return {}
    suffix = (" AND " + " AND ".join(clauses)) if clauses else ""
    cursor = connection.execute(
        "SELECT c.rowid, c.session_id, c.embedding FROM archive_chunks c "
        "JOIN archive_sessions s ON s.id = c.session_id "
        "WHERE c.embedding IS NOT NULL" + suffix,
        parameters,
    )
    minimum_cosine = float(request.get("minimum_cosine", 0.35))
    best = {}
    expected_bytes = len(query_vector) * 4
    unpack_fmt = "<%df" % len(query_vector)
    for chunk_rowid, session_id, embedding in cursor:
        blob = bytes(embedding)
        if len(blob) != expected_bytes:
            continue
        vector = struct.unpack(unpack_fmt, blob)
        vector_norm = math.sqrt(sum(value * value for value in vector))
        if vector_norm <= 0:
            continue
        score = sum(left * right for left, right in zip(vector, query_vector)) / (vector_norm * query_norm)
        if score < minimum_cosine:
            continue
        previous = best.get(session_id)
        if previous is not None and score <= previous[0]:
            continue
        best[session_id] = (score, int(chunk_rowid))
    if not best:
        return {}
    rowids = [item[1] for item in best.values()]
    snippets_by_rowid = {}
    for offset in range(0, len(rowids), 400):
        batch = rowids[offset:offset + 400]
        placeholders = ",".join("?" for _ in batch)
        for chunk_rowid, snippet in connection.execute(
            "SELECT rowid, SUBSTR(COALESCE(content, ''), 1, 1200) FROM archive_chunks WHERE rowid IN (" + placeholders + ")",
            batch,
        ):
            snippets_by_rowid[int(chunk_rowid)] = str(snippet or "")
    return {
        session_id: {
            "raw_score": score,
            "snippet": snippets_by_rowid.get(chunk_rowid, ""),
            "source": "semantic",
        }
        for session_id, (score, chunk_rowid) in best.items()
    }

def normalized_scores(matches, floor):
    if not matches:
        return {}
    values = [match["raw_score"] for match in matches.values()]
    minimum = min(values)
    maximum = max(values)
    if maximum == minimum:
        return {session_id: 1.0 for session_id in matches}
    return {
        session_id: floor + ((match["raw_score"] - minimum) / (maximum - minimum)) * (1.0 - floor)
        for session_id, match in matches.items()
    }

def combined_matches(keyword, semantic, request):
    floor = float(request.get("normalization_floor", 0.5))
    keyword_normalized = normalized_scores(keyword, floor)
    semantic_normalized = normalized_scores(semantic, floor)
    fts_weight = float(request.get("fts_weight", 0.3))
    semantic_weight = float(request.get("semantic_weight", 0.7))
    minimum_score = float(request.get("minimum_combined_score", 0.2))
    matches = {}
    for session_id in set(keyword).union(semantic):
        keyword_match = keyword.get(session_id)
        semantic_match = semantic.get(session_id)
        left = keyword_normalized.get(session_id)
        right = semantic_normalized.get(session_id)
        if left is not None and right is not None:
            score = left * fts_weight + right * semantic_weight
        elif left is not None:
            score = left * floor
        elif right is not None:
            score = right * floor
        else:
            continue
        if score < minimum_score:
            continue
        semantic_wins = (right if right is not None else float("-inf")) > (
            left if left is not None else float("-inf")
        )
        visible_match = semantic_match if semantic_wins else (keyword_match or semantic_match)
        matches[session_id] = {
            "score": score,
            "keyword_score": keyword_match["raw_score"] if keyword_match else None,
            "semantic_score": semantic_match["raw_score"] if semantic_match else None,
            "snippet": visible_match["snippet"] if visible_match else None,
            "source": visible_match["source"] if visible_match else "semantic",
        }
    return matches

def search_page(connection, request):
    page = blank_page()
    clauses, parameters = filter_sql(request.get("filter"))
    text = (request.get("text") or "").strip()
    if not text:
        where = (" WHERE " + " AND ".join(clauses)) if clauses else ""
        rows = connection.execute(
            "SELECT " + SESSION_COLUMNS + " FROM archive_sessions s" + where
            + " ORDER BY COALESCE(s.timestamp_end, s.timestamp) DESC, s.id ASC LIMIT 500",
            parameters,
        ).fetchall()
        matches = {
            row["id"]: {
                "score": 1.0,
                "keyword_score": None,
                "semantic_score": None,
                "snippet": None,
                "source": "metadata",
            }
            for row in rows
        }
    else:
        try:
            keyword = fts_matches(connection, request, clauses, parameters)
        except sqlite3.OperationalError:
            keyword = like_matches(connection, request, clauses, parameters)
        semantic = semantic_matches(connection, request, clauses, parameters)
        matches = combined_matches(keyword, semantic, request)
        if not matches:
            return page
        placeholders = ",".join("?" for _ in matches)
        rows = connection.execute(
            "SELECT " + SESSION_COLUMNS + " FROM archive_sessions s WHERE s.id IN (" + placeholders + ")",
            list(matches.keys()),
        ).fetchall()
    by_id = {row["id"]: row for row in rows}
    parent_matches = {}
    matching_children = {}
    parent_rows = {}
    for session_id, match in matches.items():
        row = by_id.get(session_id)
        if row is None:
            continue
        if bool(row["is_child"]) and row["parent_id"]:
            parent_id = row["parent_id"]
            matching_children.setdefault(parent_id, []).append(row)
            parent = by_id.get(parent_id) or fetch_session(connection, parent_id)
            if parent is None:
                continue
            parent_rows[parent_id] = parent
            if parent_id not in parent_matches or match["score"] > parent_matches[parent_id]["score"]:
                parent_matches[parent_id] = dict(match)
        else:
            parent_rows[session_id] = row
            if session_id not in parent_matches or match["score"] > parent_matches[session_id]["score"]:
                parent_matches[session_id] = dict(match)
    ordered_ids = sorted(
        parent_matches,
        key=lambda value: (
            -parent_matches[value]["score"],
            -(parent_rows[value]["timestamp_end"] or parent_rows[value]["timestamp"] or 0),
            value,
        ),
    )[:request["limit"]]
    visible = set(ordered_ids)
    page["total"] = len(parent_matches)
    page["sessions"] = [session(parent_rows[value]) for value in ordered_ids]
    page["matches"] = {value: parent_matches[value] for value in ordered_ids}
    page["matching_children"] = {
        value: [session(row) for row in matching_children.get(value, [])]
        for value in ordered_ids
        if matching_children.get(value)
    }
    page["child_counts"] = child_counts(connection, [parent_rows[value] for value in ordered_ids])
    return page

def children_page(connection, request):
    page = blank_page()
    parent = fetch_session(connection, request.get("parent_id"))
    if parent is None:
        return page
    rows = related_children(connection, parent)[:request["limit"]]
    page["total"] = len(rows)
    page["sessions"] = [session(row) for row in rows]
    return page

def messages_page(connection, request):
    page = blank_page()
    session_id = request.get("session_id")
    page["total"] = int(connection.execute(
        "SELECT COUNT(*) FROM archive_messages WHERE session_id = ?",
        [session_id],
    ).fetchone()[0])
    rows = connection.execute(
        "SELECT id, session_id, role, content, timestamp, sequence "
        "FROM archive_messages WHERE session_id = ? ORDER BY sequence ASC LIMIT ? OFFSET ?",
        [session_id, request["limit"], request["offset"]],
    ).fetchall()
    page["messages"] = [
        {
            "id": row["id"],
            "session_id": row["session_id"],
            "role": row["role"],
            "content": row["content"],
            "timestamp": row["timestamp"],
            "sequence": row["sequence"],
        }
        for row in rows
    ]
    return page

def annotations_page(connection, request):
    page = blank_page()
    rows = connection.execute(
        "SELECT id, session_id, timestamp, type, value, source "
        "FROM archive_annotations WHERE session_id = ? ORDER BY timestamp DESC, id DESC LIMIT ?",
        [request.get("session_id"), request["limit"]],
    ).fetchall()
    page["total"] = len(rows)
    page["annotations"] = [
        {
            "id": row["id"],
            "session_id": row["session_id"],
            "timestamp": row["timestamp"],
            "kind": row["type"],
            "value": row["value"],
            "source": row["source"],
        }
        for row in rows
    ]
    return page

def main():
    request = json.load(sys.stdin)
    if not isinstance(request, dict) or request.get("operation") not in ("parents", "search", "children", "messages", "annotations"):
        raise ValueError("unsupported archive operation")
    if type(request.get("limit")) is not int or not 1 <= request["limit"] <= 500 \
            or type(request.get("offset")) is not int or request["offset"] < 0:
        raise ValueError("invalid archive page")
    database_path = find_database(request)
    connection = open_database(database_path, int(request["supported_schema_version"]))
    try:
        operation = request.get("operation")
        if operation == "parents":
            page = parents_page(connection, request)
        elif operation == "search":
            page = search_page(connection, request)
        elif operation == "children":
            page = children_page(connection, request)
        elif operation == "messages":
            page = messages_page(connection, request)
        elif operation == "annotations":
            page = annotations_page(connection, request)
        else:
            raise ValueError("unsupported archive operation")
    finally:
        connection.close()
    json.dump(page, sys.stdout, separators=(",", ":"), ensure_ascii=False)

main()
