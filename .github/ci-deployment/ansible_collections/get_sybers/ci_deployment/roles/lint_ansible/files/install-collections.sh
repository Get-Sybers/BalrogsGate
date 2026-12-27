# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-ansible.yml; do not edit.
for attempt in 1 2 3; do
  if ansible-galaxy collection install --offline -r "$COLLECTION/requirements.yml"; then exit 0; fi
  echo "Attempt $attempt failed."
  if (( attempt < 3 )); then sleep $(( attempt * 15 )); fi
done
echo "::error::The collections could not be installed in three attempts."
exit 1
