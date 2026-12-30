"""What a request to the model may contain (phase 2 plan, D17): an allowlist, run by LiteLLM
before every call to a model, whatever the key.

A model provider can do more than answer: with some requests its servers act outside the
network of the platform. The agents need none of that, only messages and the tools that their
own harness runs. Everything else is refused here, also what the provider adds later. When the
harness needs a new field or kind of block, it is added here on purpose.

A callback and not a guardrail, because a request can ask to skip a guardrail. It refuses and
never edits, and its answer names the field, never its value.
"""
from fastapi import HTTPException

from litellm.integrations.custom_logger import CustomLogger

# The body of /v1/messages, as Claude Code sends it, and the plain options of the API.
FIELDS = {
    "model", "messages", "system", "tools", "tool_choice", "max_tokens", "stream", "metadata",
    "thinking", "output_config", "context_management", "temperature", "top_p", "top_k",
    "stop_sequences",
}
# What the proxy itself adds to the request before this runs. It writes them all, so a value
# from the caller does not survive.
PROXY_FIELDS = {"proxy_server_request", "litellm_metadata", "litellm_call_id", "litellm_logging_obj", "secret_fields"}
# Kinds of content, with the fields each may have. `source` and `content` are looked into.
BLOCKS = {
    "text": {"text", "citations"},
    "image": {"source"},
    "document": {"source", "title", "context", "citations"},
    "thinking": {"thinking", "signature"},
    "redacted_thinking": {"data"},
    "tool_use": {"id", "name", "input", "caller"},
    "tool_result": {"tool_use_id", "content", "is_error"},
}
SOURCES = {"base64": {"media_type", "data"}, "text": {"media_type", "data"}, "content": {"content"}}
# A tool that the caller runs: a name and a schema, and no type (or "custom").
TOOL = {"type", "name", "description", "input_schema", "cache_control", "strict", "eager_input_streaming"}


class NotAllowed(Exception):
    pass


def only(value, allowed, where):
    if not isinstance(value, dict):
        raise NotAllowed(where)
    if any(name not in allowed for name in value):
        raise NotAllowed(f"a field of {where}")


def content(value, where):
    if value is None or isinstance(value, str):
        return
    if not isinstance(value, list):
        raise NotAllowed(where)
    for i, block in enumerate(value):
        at = f"{where}[{i}]"
        kind = block.get("type") if isinstance(block, dict) else None
        if not isinstance(kind, str) or kind not in BLOCKS:
            raise NotAllowed(f"the type of {at}")
        only(block, BLOCKS[kind] | {"type", "cache_control"}, at)
        if "source" in block:
            source = block["source"]
            origin = source.get("type") if isinstance(source, dict) else None
            if not isinstance(origin, str) or origin not in SOURCES:
                raise NotAllowed(f"the type of {at}.source")
            only(source, SOURCES[origin] | {"type"}, f"{at}.source")
            if origin == "content":
                content(source.get("content"), f"{at}.source.content")
        if kind == "tool_result":
            content(block.get("content"), f"{at}.content")


def check(body):
    only(body, FIELDS | PROXY_FIELDS, "the request")
    content(body.get("system"), "system")
    messages = body.get("messages")
    if not isinstance(messages, list):
        raise NotAllowed("messages")
    for i, message in enumerate(messages):
        only(message, {"role", "content"}, f"messages[{i}]")
        content(message.get("content"), f"messages[{i}].content")
    tools = body.get("tools")
    if tools is not None and not isinstance(tools, list):
        raise NotAllowed("tools")
    for i, tool in enumerate(tools or []):
        only(tool, TOOL, f"tools[{i}]")
        if tool.get("type", "custom") != "custom":
            raise NotAllowed(f"the type of tools[{i}]")


class MessagesOnly(CustomLogger):
    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
        try:
            if call_type != "anthropic_messages":
                raise NotAllowed("this API")
            check(data)
        except NotAllowed as e:
            raise HTTPException(status_code=403, detail=f"kruzer: {e} is not allowed (messages_only.py)") from None


messages_only = MessagesOnly()
