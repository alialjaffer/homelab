#!/usr/bin/env python3
"""Refresh Hindsight's free-model list from OpenCode's public catalogs.

The router sidecar reads the ConfigMap this writes. Every free chat model in
either catalog is written, in catalog order, and one cheap paid model is
appended last as a fallback. The router tries them in order and moves on when
one fails, so no free model is preferred and none is filtered out.
"""

import json
import os
import pathlib
import ssl
import urllib.error
import urllib.request

TOKEN = os.environ["HINDSIGHT_API_LLM_API_KEY"]
NAMESPACE = os.environ.get("POD_NAMESPACE", "hindsight")
CONFIGMAP = "hindsight-free-models"
CATALOGS = (
    "https://opencode.ai/inference/go/v1/models",
    "https://opencode.ai/inference/v1/models",
)
DRY_RUN = os.environ.get("DRY_RUN") == "1"
FALLBACK_MODEL = os.environ.get("FALLBACK_MODEL", "deepseek-v4.1-flash")


def log(message):
    print(message, flush=True)


def fetch(url):
    request = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {TOKEN}",
            "Accept": "application/json",
            "User-Agent": "hindsight-free-models-sync/1.0",
        },
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        payload = json.load(response)
    if not isinstance(payload, dict) or not isinstance(payload.get("data"), list):
        raise ValueError("unexpected model list shape")
    return payload


def chat_models(payload):
    for model in payload.get("data") or []:
        if not isinstance(model, dict) or model.get("type") != "chat":
            continue
        model_id = model.get("id")
        if not isinstance(model_id, str) or not model_id.strip():
            continue
        cost = (model.get("cost") or {}).get("text") or {}
        price_in = (cost.get("input") or {}).get("price")
        price_out = (cost.get("output") or {}).get("price")
        if not isinstance(price_in, (int, float)) or not isinstance(price_out, (int, float)):
            continue
        api = (model.get("api") or {}).get("chat-completions") or {}
        base_url = api.get("base_url")
        if not isinstance(base_url, str) or not base_url.startswith(("http://", "https://")):
            continue
        yield {
            "id": model_id,
            "base_url": base_url.rstrip("/"),
            "price_in": float(price_in),
            "price_out": float(price_out),
        }


def candidates():
    free = {}
    fallback = None
    for url in CATALOGS:
        try:
            payload = fetch(url)
        except (OSError, ValueError) as exc:
            log(f"catalog {url} failed: {exc}")
            continue
        for model in chat_models(payload):
            if model["price_in"] == 0 and model["price_out"] == 0:
                free.setdefault(model["id"], model)
            elif model["id"] == FALLBACK_MODEL:
                # The Go subscription only covers the Go base; the other base
                # bills pay-as-you-go credits.
                if fallback is None or "/inference/go/" in model["base_url"]:
                    fallback = model

    models = list(free.values())
    if fallback:
        models.append(fallback)
        log(f"paid fallback last: {fallback['id']} at {fallback['base_url']}")
    return [{"id": m["id"], "base_url": m["base_url"]} for m in models]


def kube_request(method, path, body=None, content_type="application/json"):
    token = pathlib.Path(
        "/var/run/secrets/kubernetes.io/serviceaccount/token"
    ).read_text()
    context = ssl.create_default_context(
        cafile="/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
    )
    request = urllib.request.Request(
        "https://kubernetes.default.svc" + path,
        data=None if body is None else json.dumps(body).encode(),
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": content_type,
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(request, timeout=30, context=context) as response:
        raw = response.read()
    return json.loads(raw) if raw else None


def current_configmap():
    try:
        return kube_request(
            "GET", f"/api/v1/namespaces/{NAMESPACE}/configmaps/{CONFIGMAP}"
        )
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return None
        raise


def write_configmap(payload):
    existing = current_configmap()
    if existing and (existing.get("data") or {}).get("models.json") == payload:
        log("model list unchanged")
        return
    metadata = {
        "name": CONFIGMAP,
        "namespace": NAMESPACE,
        "labels": {
            "app.kubernetes.io/name": CONFIGMAP,
            "app.kubernetes.io/managed-by": "free-models-sync",
        },
    }
    if existing:
        kube_request(
            "PATCH",
            f"/api/v1/namespaces/{NAMESPACE}/configmaps/{CONFIGMAP}",
            {"metadata": metadata, "data": {"models.json": payload}},
            "application/merge-patch+json",
        )
    else:
        kube_request(
            "POST",
            f"/api/v1/namespaces/{NAMESPACE}/configmaps",
            {
                "apiVersion": "v1",
                "kind": "ConfigMap",
                "metadata": metadata,
                "data": {"models.json": payload},
            },
        )
    log("model list updated")


def main():
    models = candidates()
    if not models:
        log("no free model found in the catalogs; leaving the ConfigMap unchanged")
        return
    for model in models:
        log(f"free model: {model['id']}")

    payload = json.dumps(models, indent=2) + "\n"
    if DRY_RUN:
        log(payload)
        return
    write_configmap(payload)


if __name__ == "__main__":
    main()
