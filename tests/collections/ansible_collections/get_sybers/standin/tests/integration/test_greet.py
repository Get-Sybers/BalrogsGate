"""The greet filter inside a play."""

from __future__ import annotations

import subprocess

PLAY = """
- name: Greet
  hosts: localhost
  gather_facts: false
  tasks:
    - name: The filter greets inside a play
      ansible.builtin.assert:
        that: "'world' | get_sybers.standin.greet == 'Hello, world'"
"""


def test_greet_in_a_play(tmp_path) -> None:
    """Ansible resolves the installed collection's filter."""
    playbook = tmp_path / "greet.yml"
    playbook.write_text(PLAY)
    result = subprocess.run(["ansible-playbook", "-i", "localhost,", str(playbook)], capture_output=True, check=False, text=True)
    assert result.returncode == 0, result.stdout + result.stderr
