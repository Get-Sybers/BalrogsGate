"""The greet filter."""

from __future__ import annotations

from ansible_collections.get_sybers.standin.plugins.filter.greet import FilterModule, greet


def test_greet() -> None:
    """A name is greeted, an empty one too."""
    assert greet("world") == "Hello, world"
    assert greet("") == "Hello, "


def test_the_filter_is_named() -> None:
    """Ansible finds the filter by its name."""
    assert FilterModule().filters() == {"greet": greet}
