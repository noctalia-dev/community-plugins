"""Umbriel per-output VRR policy and scoped runtime override operations."""
import json

POLICIES = ("disabled", "always", "fullscreen", "fullscreen_any")
VRR_KEYS = ("vrrPolicy", "vrrOverride", "vrrSelector")


def selector_for(outputs, connector, identity):
    """Umbriel gives matching monitor identity rules priority over connector rules."""
    selectors = {}
    for key in outputs:
        lower = key.lower()
        if lower in selectors:
            raise ValueError("Ambiguous Umbriel output configuration")
        selectors[lower] = key
    if identity and identity.lower() in selectors:
        return selectors[identity.lower()]
    return selectors.get(connector.lower(), connector)


def vrr_key(selector):
    return "output." + json.dumps(selector, ensure_ascii=False) + ".vrr"


def policy_snapshot(config, reply, connector, identity):
    selector = selector_for(config, connector, identity)
    key = vrr_key(selector)
    value = reply("config-get", [key])
    if value.get("err") == "unknown config key: " + key:
        return {"vrrPolicy": "disabled", "vrrOverride": False, "vrrSelector": selector}
    state = value.get("ok")
    if (not isinstance(state, dict) or state.get("value") not in POLICIES
            or type(state.get("override")) is not bool):
        raise ValueError("Umbriel did not report a valid VRR policy")
    return {"vrrPolicy": state["value"], "vrrOverride": state["override"], "vrrSelector": selector}


def set_policy(reply, selector, policy):
    key = vrr_key(selector)
    if policy is None:
        result = reply("config-unset", [key])
    elif policy in POLICIES:
        result = reply("config-set", [key, json.dumps(policy)])
    else:
        raise ValueError("Unsupported Umbriel VRR policy")
    if "err" in result or "ok" not in result:
        raise ValueError(f"Umbriel refused the VRR policy: {result.get('err', 'invalid reply')}")


def vrr_changes(before, desired):
    return {name: state for name, state in desired.items() if state.get("vrrPolicy") is not None
            and (state["vrrPolicy"], state.get("vrrOverride")) !=
                (before.get(name, {}).get("vrrPolicy"), before.get(name, {}).get("vrrOverride"))}
