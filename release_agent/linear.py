"""Linear GraphQL: open issues assigned to me, with text for extraction."""
import json
import urllib.request

API = "https://api.linear.app/graphql"

_FIELDS = """
  id identifier title url updatedAt createdAt
  state { name type }
  creator { name }
  description
  comments(first: 30) { nodes { body createdAt user { name } } }
"""


class Linear:
    def __init__(self, api_key):
        self.key = api_key

    def gql(self, query, variables=None):
        req = urllib.request.Request(API, data=json.dumps({"query": query, "variables": variables or {}}).encode(),
                                     headers={"Authorization": self.key, "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=30) as r:
            d = json.load(r)
        if d.get("errors"):
            raise RuntimeError(f"linear: {d['errors'][0].get('message')}")
        return d["data"]

    def open_assigned(self, since_iso):
        """Issues assigned to me, not done/canceled, created after since_iso."""
        q = f"""query($since: DateTimeOrDuration) {{
          issues(first: 50, orderBy: createdAt, filter: {{
            assignee: {{ isMe: {{ eq: true }} }},
            state: {{ type: {{ nin: ["completed", "canceled"] }} }},
            createdAt: {{ gt: $since }} }}) {{ nodes {{ {_FIELDS} }} }} }}"""
        return self.gql(q, {"since": since_iso})["issues"]["nodes"]

    def issue(self, ident):
        q = f"query($id: String!) {{ issue(id: $id) {{ {_FIELDS} }} }}"
        return self.gql(q, {"id": ident})["issue"]

    def comment(self, issue_id, body):
        q = "mutation($i: CommentCreateInput!) { commentCreate(input: $i) { success } }"
        return self.gql(q, {"i": {"issueId": issue_id, "body": body}})


def issue_text(issue, max_desc=8000, max_comment=1500):
    """Flatten title + description + comments (oldest first) into the text the AI and evidence checks use."""
    parts = [f"# {issue['title']}", (issue.get("description") or "")[:max_desc]]
    comments = sorted(issue.get("comments", {}).get("nodes", []), key=lambda c: c["createdAt"])
    for c in comments[-10:]:
        who = (c.get("user") or {}).get("name") or "?"
        parts.append(f"\n--- 评论 {who} {c['createdAt'][:16]}:\n{c['body'][:max_comment]}")
    return "\n".join(parts)
