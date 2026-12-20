"""Single-destination requests for the Mac preview's verified Drive opens."""

import re
import unicodedata
from urllib.parse import urlencode

from .instant import Intent, MAX_LINK_CHARS

_TAB = r"(?:open (?:up )?)?(?:a )?new (?:browser )?tab"
_SEARCH = r"(?:(?:do (?:like )?(?:a )?(?:simple )?)?(?:google )?search (?:the web )?(?:for )?|google )"
_WIFI = r"wi[ -]?fi"
_SETTINGS = r"(?:my |the )?system settings"
_OPEN = r"(?:open (?:up )?|go to |show (?:me )?|find |check )"


def match(text: str) -> Intent | None:
    if len(text) > 300 or "\n" in text or "\r" in text:
        return None
    s = unicodedata.normalize("NFKC", text).replace("‐", "-").replace("’", "'")
    s = " ".join(s.split()).strip(" .!?")
    s = re.sub(r"^(?:(?:um|uh|please|freefall|can you|could you|would you),? )+", "", s, flags=re.I)
    s = re.sub(r",? please$", "", s, flags=re.I)
    s = re.sub(r"\b(?:uh|um) ", "", s, flags=re.I)
    low = s.lower()
    if re.fullmatch(_TAB, low):
        return Intent("open", text="New Browser Tab", verified=True)

    # Accept free text only after an explicit web request. Never treat a
    # compound instruction or a local search as a query to send to Google.
    tab = re.match(_TAB + r"[,;]? (?:(?:and )?(?:then )?)", s, re.I)
    rest = s[tab.end() :] if tab else s
    search = re.match(_SEARCH, rest, re.I)
    query = None
    if search and (tab or re.match(r"google |search the web |(?:do )?a google search ", rest, re.I)):
        query = rest[search.end() :]
    elif weather := re.fullmatch(
        r"(?:find |look up |check |show me |get |"
        + _SEARCH
        + r")(?:the )?(weather(?: forecast)?(?: (?:in|for|today|tomorrow) .+| today| tomorrow)?)",
        rest,
        re.I,
    ):
        query = weather[1]
    if (
        query
        and re.fullmatch(r"[\w][\w ,'’-]{0,119}", query)
        and not re.search(r"\b(and|then|after|before|also|password|passcode|secret|token|api key)\b", query, re.I)
    ):
        url = "https://www.google.com/search?" + urlencode({"q": query})
        if len(url) <= MAX_LINK_CHARS:
            return Intent("open", text=url, verified=True)

    if re.fullmatch(_OPEN + _SETTINGS, low):
        return Intent("open", text="System Settings", verified=True)
    # The destination is a fixed pane or a specific read-only annotation.
    low = low.replace(",", "").replace("mac-address", "mac address")
    low = re.sub(r"^" + _OPEN + _SETTINGS + r" (?=(?:find|locate|check|go to|show|open) )", "", low)
    low = re.sub(r"^locate ", "find ", low)
    low = re.sub(r"^" + _OPEN + _SETTINGS + r" (?:and (?:then )?|to )", "", low)
    low = re.sub(r" (?:in|under) " + _SETTINGS + "$", "", low)
    low = re.sub(r"^" + _OPEN, "", low)
    # Dictation may omit commas and apostrophes, or say "network" explicitly.
    # Match the entire request so "turn it off" never becomes navigation.
    connected = (
        r"(?:the |my )?(?:current |connected )?"
        + _WIFI
        + r"(?: network| connection)?(?: (?:that )?(?:i'm|im|i am|we're|we are) (?:currently )?connected to)?"
    )
    if re.fullmatch(
        connected + r" (?:and |then |and then )?(?:circle|highlight) (?:my |the |its )?"
        r"(?:wi[ -]?fi )?(?:mac|m a c) address(?: on (?:the )?screen)?",
        low,
    ):
        return Intent("open", text="Wi-Fi Address (circle)", verified=True)
    if re.fullmatch(r"(?:the |my )?" + _WIFI + r"(?: settings| connection| pane)?", low):
        return Intent("open", text="Wi-Fi Settings", verified=True)
    if re.fullmatch(r"(?:circle|highlight) (?:the |my )?" + _WIFI + r"(?: settings)?", low):
        return Intent("open", text="Wi-Fi Settings (circle)", verified=True)
    if re.fullmatch(r"(?:circle|highlight) (?:the |my )?(?:connected |current )?" + _WIFI + r" (?:name|network)", low):
        return Intent("open", text="Wi-Fi Network (circle)", verified=True)
    if (
        re.fullmatch(
            r"(?:" + _WIFI + r"(?: connection| settings| the one i'm connected to)? (?:and )?(?:find )?)?"
            r"(?:circle |highlight )?(?:my |the )?(?:" + _WIFI + r" )?mac address(?: for (?:the )?" + _WIFI + r")?"
            r"(?: and circle (?:it|the mac address)(?: on screen)?)?",
            low,
        )
        and re.search(_WIFI, low)
        and ("circle" in low or "highlight" in low)
    ):
        return Intent("open", text="Wi-Fi Address (circle)", verified=True)
    return None
