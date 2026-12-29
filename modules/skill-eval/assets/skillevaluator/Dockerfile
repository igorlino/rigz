# Sandbox image for SkillEvaluator (https://github.com/NVIDIA/SkillEvaluator).
# Supply chain: base image pinned by digest; every Python dependency, plus the
# SkillSpector wheel, installed from requirements.txt with --require-hashes.
# Gitleaks is fetched by SkillEvaluator itself, which verifies its pinned SHA-256.
# Regenerate the lock with `rigz ai skill-image -L <skillevaluator-version>`.
# Tier 3 (live agent runs) is not supported: it needs a Docker socket, which
# would defeat the sandbox. Tier 1 and Tier 2 only.
FROM python:3.12-slim@sha256:5e2bdb1b0d542d5039cffb8181c65930093949194a65c365dfb1b0fe13a4fa5b

ENV PIP_NO_INPUT=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    HOME=/home/skillevaluator \
    XDG_CACHE_HOME=/home/skillevaluator/.cache

COPY requirements.txt /tmp/requirements.txt

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates git \
    && rm -rf /var/lib/apt/lists/* \
    && python -m pip install --no-cache-dir --require-hashes --no-deps -r /tmp/requirements.txt \
    && rm /tmp/requirements.txt \
    && skillevaluator --version \
    && skillspector --version

RUN useradd --create-home --uid 10001 --shell /usr/sbin/nologin skillevaluator \
    && mkdir -p /output /workspace \
    && chown skillevaluator:skillevaluator /output

USER skillevaluator

# Warm-up scan so the pinned Gitleaks is cached and `eval` can run with --network none.
RUN skillevaluator validate /dev/null --no-llm --tiers 1 >/dev/null 2>&1 || true

ENTRYPOINT ["skillevaluator"]
CMD ["--help"]
