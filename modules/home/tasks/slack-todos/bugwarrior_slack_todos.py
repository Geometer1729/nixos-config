"""Bugwarrior service for Slack To-dos (the tab that replaced Later in Oct 2026).

Slack has no public API for To-dos. This reads them with saved.list, the
internal method the Slack client uses, which needs a browser session: the
xoxc token and the d cookie (see slack-session-save). Bot and OAuth tokens get
not_allowed_token_type.
"""

import datetime
import html
import logging
import re
import time
import typing

import requests

from bugwarrior import config
from bugwarrior.services import Client, Issue, Service

log = logging.getLogger(__name__)

TITLE_LENGTH = 80


class SlackTodosConfig(config.ServiceConfig):
    service: typing.Literal["slacktodos"]
    token: str
    cookie: str
    # To-dos added before this date are left alone.
    since: datetime.date


class SlackTodoIssue(Issue):
    ID = "slackid"
    URL = "slackurl"
    CHANNEL = "slackchannel"
    AUTHOR = "slackauthor"
    TITLE = "slacktitle"
    ADDED = "slackadded"

    UDAS = {
        ID: {"type": "string", "label": "Slack To-do"},
        URL: {"type": "string", "label": "Slack URL"},
        CHANNEL: {"type": "string", "label": "Slack Channel"},
        AUTHOR: {"type": "string", "label": "Slack Author"},
        TITLE: {"type": "string", "label": "Slack Title"},
        ADDED: {"type": "date", "label": "Slack To-do Added"},
    }

    UNIQUE_KEY = (ID,)

    def to_taskwarrior(self):
        return {
            "project": None,
            "priority": self.config.default_priority,
            "tags": [],
            self.ID: self.record["id"],
            self.URL: self.record["url"],
            self.CHANNEL: self.record["channel"],
            self.AUTHOR: self.record["author"],
            self.TITLE: self.record["title"],
            self.ADDED: datetime.datetime.fromtimestamp(
                self.record["added"], datetime.timezone.utc
            ),
        }

    def get_default_description(self):
        return f"Slack #{self.record['channel']}: {self.record['title']}"


def plain(text: str, user_name) -> str:
    """Slack mrkdwn to plain text."""
    text = re.sub(r"<@(\w+)(?:\|[^>]*)?>", lambda m: "@" + user_name(m[1]), text)
    text = re.sub(r"<!subteam\^\w+(?:\|([^>]*))?>", lambda m: m[1] or "@group", text)
    text = re.sub(r"<!(\w+)(?:\|[^>]*)?>", r"@\1", text)
    text = re.sub(r"<#\w+\|([^>]*)>", r"#\1", text)
    text = re.sub(r"<([^>|]+)\|([^>]+)>", r"\2", text)
    text = re.sub(r"<([^>]+)>", r"\1", text)
    text = html.unescape(text)
    text = re.sub(r":[\w+'-]+:", "", text)
    text = re.sub(r"(?<!\w)([*_~])(\S(?:.*?\S)?)\1(?!\w)", r"\2", text)
    return text


def title(text: str) -> str:
    """The first non-empty line, cut at a word boundary."""
    for line in text.splitlines():
        line = re.sub(r"\s+", " ", line).strip(" >•-–—")
        if line:
            break
    else:
        return "(no text)"
    if len(line) <= TITLE_LENGTH:
        return line
    return line[:TITLE_LENGTH].rsplit(" ", 1)[0] + "…"


class SlackTodosService(Service, Client):
    API_VERSION = 1.0
    ISSUE_CLASS = SlackTodoIssue
    CONFIG_SCHEMA = SlackTodosConfig

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.session = requests.Session()
        self.session.headers["Authorization"] = f"Bearer {self.get_secret('token')}"
        self.session.headers["Cookie"] = f"d={self.get_secret('cookie')}"
        self.users: dict[str, str] = {}
        self.channels: dict[str, str] = {}

    @staticmethod
    def get_keyring_service(service_config):
        return "slacktodos://slack.com"

    def api(self, method: str, **params) -> dict:
        for _ in range(5):
            response = self.session.post(f"https://slack.com/api/{method}", data=params)
            if response.status_code != 429:
                break
            time.sleep(int(response.headers.get("Retry-After", "5")))
        result = self.json_response(response)
        if not result.get("ok"):
            raise RuntimeError(f"Slack {method}: {result.get('error')}")
        return result

    def user_name(self, user: str) -> str:
        if user not in self.users:
            try:
                profile = self.api("users.info", user=user)["user"]
                self.users[user] = (
                    profile.get("profile", {}).get("display_name")
                    or profile.get("real_name")
                    or profile.get("name")
                    or user
                )
            except RuntimeError:
                self.users[user] = user
        return self.users[user]

    def channel_name(self, channel: str) -> str:
        if channel not in self.channels:
            info = self.api("conversations.info", channel=channel)["channel"]
            if info.get("is_im"):
                name = "dm-" + self.user_name(info["user"])
            elif info.get("is_mpim"):
                name = "group-dm"
            else:
                name = info.get("name", channel)
            self.channels[channel] = name
        return self.channels[channel]

    def message(self, channel: str, ts: str) -> typing.Optional[dict]:
        window = dict(channel=channel, latest=ts, oldest=ts, inclusive="true")
        found = self.api("conversations.history", limit=1, **window)["messages"]
        if not found:
            # Thread replies are only in conversations.replies.
            found = self.api("conversations.replies", ts=ts, **window)["messages"]
        return next((m for m in found if m.get("ts") == ts), None)

    def todos(self):
        cursor = ""
        while True:
            page = self.api("saved.list", filter="todo", limit=50, cursor=cursor)
            yield from page.get("saved_items", [])
            cursor = page.get("response_metadata", {}).get("next_cursor", "")
            if not cursor:
                return

    def issues(self):
        since = datetime.datetime.combine(
            self.config.since, datetime.time(), datetime.timezone.utc
        ).timestamp()
        for item in self.todos():
            if item.get("date_created", 0) < since or item.get("is_archived"):
                continue
            if item.get("item_type") != "message" or item.get("state") == "completed":
                continue
            channel, ts = item["item_id"], item["ts"]
            message = self.message(channel, ts) or {}
            author = message.get("user")
            yield self.get_issue_for_record(
                {
                    "id": f"{channel}:{ts}",
                    "url": self.api("chat.getPermalink", channel=channel, message_ts=ts)[
                        "permalink"
                    ],
                    "channel": self.channel_name(channel),
                    "author": self.user_name(author)
                    if author
                    else message.get("username")
                    or message.get("bot_profile", {}).get("name", ""),
                    "title": title(plain(message.get("text", ""), self.user_name))
                    if message
                    else "(message not found)",
                    "added": item["date_created"],
                }
            )
