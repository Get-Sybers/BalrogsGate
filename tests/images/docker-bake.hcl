# The stand-in images BalrogsGate's own CI runs its container workflows on: a
# group with two targets, one of them built from the other, each with a
# context of its own.
group "default" {
  targets = ["base", "greeting"]
}

target "base" {
  context = "tests/images/base"
}

target "greeting" {
  context = "tests/images/greeting"
  contexts = {
    "base:local" = "target:base"
  }
}
