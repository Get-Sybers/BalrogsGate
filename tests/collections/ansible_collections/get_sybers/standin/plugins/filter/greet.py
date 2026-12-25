"""A filter that greets a name."""

from __future__ import annotations

DOCUMENTATION = r"""
name: greet
author: Get-Sybers (@Get-Sybers)
version_added: 0.0.1
short_description: Greet a name
description:
  - Returns a greeting for the name it is given.
options:
  _input:
    description: The name to greet.
    type: str
    required: true
"""

EXAMPLES = r"""
- name: Greet the world
  ansible.builtin.debug:
    msg: "{{ 'world' | get_sybers.standin.greet }}"
"""

RETURN = r"""
_value:
  description: The greeting.
  type: str
"""


def greet(name: str) -> str:
    """Return the greeting for a name."""
    return f"Hello, {name}"


class FilterModule:
    """The filters of this file."""

    def filters(self) -> dict:
        """Name each filter."""
        return {"greet": greet}
