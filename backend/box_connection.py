"""Run in the target Hermes workspace. Probe lists MCP tools without executing them."""
import argparse
import json
import logging
import sys

from hermes_cli.config import atomic_config_write, get_config_path, get_env_value, load_config, read_raw_config
from hermes_cli.mcp_config import _probe_single_server
from hermes_cli.tools_config import _get_platform_tools, enabled_mcp_server_names
from hermes_cli.web_routers._common import config_write_scope

NAME = "simular_box"
KEY = "MCP_BOX_API_KEY"
URL = "https://mcp.box.simular.ai/mcp"


def inspect_box(*, enable=False, probe=False):
    # Only bind an existing credential to the known provider. Preserve custom
    # servers, plugin-owned names, alternate endpoints and explicit disablement.
    with config_write_scope(None):
        config = read_raw_config()
        servers = config.get("mcp_servers") or {}
        entry = servers.get(NAME)
        credential = get_env_value(KEY)
        if enable and entry is None:
            if not credential:
                raise ValueError("missing_saved_credential")
            if NAME in enabled_mcp_server_names(load_config()):
                raise ValueError("name_owned_by_another_provider")
            config["mcp_servers"] = servers
            servers[NAME] = {
                "url": URL, "trust": "untrusted", "headers": {"Authorization": "Bearer " + "${" + KEY + "}"}
            }
            atomic_config_write(get_config_path(), config)
        raw = (read_raw_config().get("mcp_servers") or {}).get(NAME)
        effective = load_config()
        available = NAME in _get_platform_tools(effective, "api_server")
    result = {"credential_present": bool(credential), "registered": raw is not None,
              "enabled_for_api_server": available}
    if probe and raw is not None and available:
        if raw.get("url") != URL or raw.get("command"):
            raise ValueError("custom_endpoint_requires_separate_verification")
        server = (effective.get("mcp_servers") or {})[NAME].copy()
        if (raw.get("headers") or {}).get("Authorization") == "Bearer ${MCP_BOX_API_KEY}":
            if not credential:
                raise ValueError("missing_saved_credential")
            server["headers"] = {**server.get("headers", {}), "Authorization": "Bearer " + credential}
        tools = _probe_single_server(NAME, server, connect_timeout=15)
        result["tool_count"] = len(tools)
        result["has_box_status"] = any(name == "box_status" or name.endswith("_box_status") for name, _ in tools)
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--enable", action="store_true")
    parser.add_argument("--probe", action="store_true")
    options = parser.parse_args()
    logging.disable(logging.CRITICAL)
    try:
        print(json.dumps(inspect_box(enable=options.enable, probe=options.probe)))
    except Exception as error:
        # Vendor exceptions can contain headers or request bodies.
        print(json.dumps({"error_type": type(error).__name__}), file=sys.stderr)
        sys.exit(1)
