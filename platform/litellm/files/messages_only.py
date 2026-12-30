"""What a request to the model may contain (phase 2 plan, D17): an allowlist, run by LiteLLM
before every call to a model, whatever the key.

A model provider can do more than answer: with some requests its servers act outside the
network of the platform. The agents need none of that, only messages and the tools that their
own harness runs. Everything else is refused here, also what the provider adds later. When the
harness needs a new field or kind of block, it is added here on purpose.

A callback, so that it always runs. It refuses and never edits. Its answer names the field, never
a value: that is how a new version of the harness is diagnosed.
"""
from fastapi import HTTPException

from litellm.integrations.custom_logger import CustomLogger

# The body of /v1/messages, as Claude Code sends it, and the plain options of the API.
FIELDS = {
    "model", "messages", "system", "tools", "tool_choice", "max_tokens", "stream", "metadata",
    "thinking", "output_config", "context_management", "temperature", "top_p", "top_k",
    "stop_sequences",
}
# What the proxy adds before this runs, some of it from the request's headers. None of it goes to
# the provider, except provider_specific_header, which is looked into.
PROXY_FIELDS = {
    "proxy_server_request", "litellm_metadata", "litellm_call_id", "litellm_logging_obj", "secret_fields",
    "litellm_session_id", "litellm_trace_id", "drop_params", "provider_specific_header",
}
PROVIDER_HEADER = {"custom_llm_provider", "extra_headers", "native_anthropic_messages_only"}
# Any other header would replace the platform's. A beta only opens fields, and those are listed here.
HEADERS = {"anthropic-version", "anthropic-beta"}
# The options that are objects, with the fields and the types each may have.
OPTIONS = {
    "thinking": ({"type", "display", "budget_tokens"}, {"adaptive", "enabled", "disabled"}),
    "tool_choice": ({"type", "name", "disable_parallel_tool_use"}, {"auto", "any", "tool", "none"}),
    "output_config": ({"effort", "format"}, None),
    "cache_control": ({"type", "ttl", "scope"}, {"ephemeral"}),
    "citations": ({"enabled"}, None),
    "caller": ({"type"}, {"direct"}),
}
EDIT = {"type", "keep", "trigger", "clear_at_least", "exclude_tools", "clear_tool_inputs"}
EDITS = {"clear_thinking_20251015", "clear_tool_uses_20250919"}
# Kinds of content, with the fields each may have. `source` and `content` are looked into.
BLOCKS = {
    "text": {"text", "citations"},  # citations: only empty, as the provider may answer it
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
    for name in value:
        if name not in allowed:
            raise NotAllowed(f"the field {str(name)[:40]!r} of {where}")


def kind(value, allowed, where):
    found = value.get("type") if isinstance(value, dict) else None
    if not isinstance(found, str) or found not in allowed:
        raise NotAllowed(f"the type of {where}")
    return found


def options(value, where):
    for name, (fields, types) in OPTIONS.items():
        if value.get(name) is not None:
            only(value[name], fields, f"{where}.{name}")
            if types:
                kind(value[name], types, f"{where}.{name}")


def content(value, where):
    if value is None or isinstance(value, str):
        return
    if not isinstance(value, list):
        raise NotAllowed(where)
    for i, block in enumerate(value):
        at = f"{where}[{i}]"
        found = kind(block, BLOCKS, at)
        only(block, BLOCKS[found] | {"type", "cache_control"}, at)
        if found == "text" and block.get("citations"):
            raise NotAllowed(f"{at}.citations")
        options({**block, "citations": None} if found == "text" else block, at)
        if "source" in block:
            source = block["source"]
            origin = kind(source, SOURCES, f"{at}.source")
            only(source, SOURCES[origin] | {"type"}, f"{at}.source")
            if origin == "content":
                content(source.get("content"), f"{at}.source.content")
        if found == "tool_result":
            content(block.get("content"), f"{at}.content")


def listed(value, where):
    if value is None:
        return []
    if not isinstance(value, list):
        raise NotAllowed(where)
    return list(enumerate(value))


def check(body):
    only(body, FIELDS | PROXY_FIELDS, "the request")
    options(body, "the request")
    headers = body.get("provider_specific_header")
    for i, entry in listed([headers] if isinstance(headers, dict) else headers, "provider_specific_header"):
        only(entry, PROVIDER_HEADER, f"provider_specific_header[{i}]")
        only(entry.get("extra_headers") or {}, HEADERS, f"provider_specific_header[{i}].extra_headers")
    if (body.get("output_config") or {}).get("format") is not None:
        kind(body["output_config"]["format"], {"json_schema"}, "output_config.format")
    if body.get("context_management") is not None:
        only(body["context_management"], {"edits"}, "context_management")
        for i, edit in listed(body["context_management"].get("edits"), "context_management.edits"):
            kind(edit, EDITS, f"context_management.edits[{i}]")
            only(edit, EDIT, f"context_management.edits[{i}]")
    content(body.get("system"), "system")
    for i, message in listed(body.get("messages"), "messages"):
        only(message, {"role", "content"}, f"messages[{i}]")
        content(message.get("content"), f"messages[{i}].content")
    for i, tool in listed(body.get("tools"), "tools"):
        only(tool, TOOL, f"tools[{i}]")
        if "type" in tool:
            kind(tool, {"custom"}, f"tools[{i}]")
        options(tool, f"tools[{i}]")


class MessagesOnly(CustomLogger):
    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
        try:
            if call_type != "anthropic_messages":
                raise NotAllowed("this API")
            check(data)
        except NotAllowed as e:
            raise HTTPException(status_code=403, detail=f"kruzer: {e} is not allowed (messages_only.py)") from None


messages_only = MessagesOnly()
