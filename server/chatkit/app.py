"""OpenAI ChatKit transport for the canvas. Durable history lives in the browser."""
import asyncio
import json
import os
from datetime import datetime, timezone
from pathlib import Path

from agents import Agent, FunctionTool, ModelSettings, OpenAIChatCompletionsModel, Runner, RunConfig
from chatkit.agents import AgentContext, stream_agent_response
from chatkit.errors import CustomStreamError
from chatkit.server import ChatKitServer
from chatkit.store import NotFoundError, Store
from chatkit.types import ClientEffectEvent, Page, ThreadMetadata
from openai import AsyncOpenAI, DefaultAsyncHttpxClient
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import Response, StreamingResponse
from starlette.routing import Route

published_recipient = "https://totokens.cc/v1"
model_url = os.environ.get("WRITE_MODEL_URL", published_recipient)
client = AsyncOpenAI(
    base_url=model_url,
    http_client=DefaultAsyncHttpxClient(follow_redirects=False),
    api_key=(Path(os.environ["CREDENTIALS_DIRECTORY"]) / "ai-key").read_text().strip(),
    max_retries=0, timeout=75,
)
model = OpenAIChatCompletionsModel(model="gpt-6.2-sol", openai_client=client)


class LocalThread(Store):
    """One authenticated request gets its own store. No thread is shared between browsers."""

    def __init__(self, thread_id):
        self.thread = ThreadMetadata(id=thread_id, created_at=datetime.now(timezone.utc))
        self.items = {}

    def generate_thread_id(self, context):
        return self.thread.id

    async def load_thread(self, thread_id, context):
        if not self.thread or thread_id != self.thread.id:
            raise NotFoundError()
        return self.thread

    async def save_thread(self, thread, context):
        self.thread = thread

    async def load_threads(self, limit, after, order, context):
        return Page(data=[self.thread] if self.thread and not after else [])

    async def load_thread_items(self, thread_id, after, limit, order, context):
        await self.load_thread(thread_id, context)
        items = list(self.items.values())
        if order == "desc":
            items.reverse()
        if after:
            indices = [i for i, item in enumerate(items) if item.id == after]
            items = items[indices[0] + 1:] if indices else []
        return Page(data=items[:limit], has_more=len(items) > limit,
                    after=items[limit-1].id if limit and len(items) > limit else None)

    async def save_item(self, thread_id, item, context):
        await self.load_thread(thread_id, context)
        self.items[item.id] = item

    add_thread_item = save_item

    async def load_item(self, thread_id, item_id, context):
        await self.load_thread(thread_id, context)
        if item_id not in self.items:
            raise NotFoundError()
        return self.items[item_id]

    async def delete_thread_item(self, thread_id, item_id, context):
        await self.load_item(thread_id, item_id, context)
        del self.items[item_id]

    async def delete_thread(self, thread_id, context):
        await self.load_thread(thread_id, context)
        self.items.clear()
        self.thread = None

    # Attachments arrive as at most two validated page previews in request context.
    async def load_attachment(self, attachment_id, context):
        raise NotFoundError()

    async def save_attachment(self, attachment, context):
        raise ValueError("Use canvas previews")

    async def delete_attachment(self, attachment_id, context):
        raise NotFoundError()


def canvas_tool(spec):
    name = spec["name"]

    async def invoke(ctx, args):
        data = json.loads(args)
        if ctx.context.request_context.get("proposal"):
            raise ValueError("Only one canvas output per question")
        ctx.context.request_context["proposal"] = {**data, "kind": name}
        if results := ctx.context.request_context.get("toolResults"):
            return results[name]
        return {"text": "文字已准备好", "diagram": "图像已生成", "sheet": "Excel 已生成",
                "previous": "上一条回答已准备好"}[name]

    return FunctionTool(name=name, description=spec["description"],
                        params_json_schema=spec["parameters"], on_invoke_tool=invoke)


class CanvasChat(ChatKitServer):
    async def respond(self, thread, input_user_message, context):
        ctx = AgentContext(thread=thread, store=self.store, request_context=context)
        agent = Agent(name="Canvas tutor", model=model, instructions=context["instructions"],
                      tools=[canvas_tool(t["function"]) for t in context["tools"]],
                      tool_use_behavior="stop_on_first_tool",
                      model_settings=ModelSettings(parallel_tool_calls=False,
                                                   extra_body={"max_completion_tokens": 4800}))
        content = [{"type": "input_text", "text": input_user_message.content[0].text}]
        content.extend({"type": "input_image", "image_url": image, "detail": "auto"}
                       for image in [context.get("image"), *context["pages"]] if image)
        run = Runner.run_streamed(agent, [*context["history"], {"role": "user", "content": content}],
                                  context=ctx, max_turns=1, run_config=RunConfig(tracing_disabled=True))
        try:
            async for event in stream_agent_response(ctx, run):
                yield event
            if proposal := context.get("proposal"):
                yield ClientEffectEvent(name="canvas.proposal", data=proposal)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            # Never include provider payloads (which can contain student work) in logs.
            print("Canvas model request failed:", type(error).__name__, flush=True)
            raise CustomStreamError(context.get("streamError", "AI 回答中断，请重试"), allow_retry=True) from None
        finally:
            run.cancel()


async def chat(request: Request):
    context = await request.json()
    if context.get("requiredRecipient") is not None and (
        context["requiredRecipient"] != "to-tokens-v1" or model_url.rstrip("/") != published_recipient
    ):
        return Response(status_code=503)
    thread_id = context["threadId"]
    params = {"input": {"content": [{"type": "input_text", "text": context["question"] or "解释这张画布"}],
                        "attachments": [], "inference_options": {}}}
    operation = "threads.create"
    if context["history"]:
        operation = "threads.add_user_message"
        params["thread_id"] = thread_id
    server = CanvasChat(LocalThread(thread_id))
    stream = await server.process(json.dumps({"type": operation, "params": params}), context)
    return StreamingResponse(stream, media_type="text/event-stream")


async def recipient(request: Request):
    return Response(status_code=204 if model_url.rstrip("/") == published_recipient else 503)


app = Starlette(routes=[Route("/chat", chat, methods=["POST"]), Route("/recipient", recipient, methods=["GET"])])
