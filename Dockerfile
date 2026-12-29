# Generic Odoo 20.0 base image — deployment tooling (entrypoint, module-setup
# script, config templating) baked in, but NO proprietary addons. Published
# as ordomatics/odoo:20.0 on Docker Hub (public). Used as:
#   1. The seed image for every new Tier2 client's first onboarding, before
#      their own CI has produced a real image.
#   2. The FROM base for client forks of this template (see main/dev
#      branches) — so a client's own image never depends on Ordomatics's
#      own internal, proprietary image (ordomatics/clients/ordomatics).
FROM odoo:20.0

USER root

# unixodbc-dev + msodbcsql18: needed for pyodbc (llm_mssql).
# ffmpeg: WhatsApp voice notes are converted to OGG Opus before they're sent.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      postgresql-client \
      gettext-base \
      git \
      gosu \
      curl \
      gnupg \
      ffmpeg \
      unixodbc-dev \
      locales && \
    locale-gen en_US.UTF-8 && \
    curl https://packages.microsoft.com/keys/microsoft.asc | \
      gpg --dearmor -o /usr/share/keyrings/microsoft-prod.gpg && \
    . /etc/os-release && \
    echo "deb [arch=amd64 signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/${ID}/${VERSION_ID}/prod ${VERSION_CODENAME} main" \
      > /etc/apt/sources.list.d/mssql-release.list && \
    apt-get update && \
    ACCEPT_EULA=Y apt-get install -y --no-install-recommends msodbcsql18 && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /var/log/odoo /mnt/extra-addons /var/lib/odoo/addons/20.0 && \
    chown -R odoo:odoo /var/log/odoo /mnt /var/lib/odoo && \
    chmod 755 /var/log/odoo

# Generated above: the official 17.0, 19.0 and 20.0 images ship only C.utf8.
ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8

COPY ./requirements.txt /tmp/requirements.txt
# --ignore-installed: several debian-packaged Python libs (typing_extensions,
# idna, etc.) ship without a pip RECORD file, which makes a normal upgrade
# fail with "Cannot uninstall ... RECORD file not found". Sidesteps all of
# them at once instead of allowlisting each by name.
# --break-system-packages (PEP 668) is only understood by pip 23.0.1+ — this
# image's base OS and pip version determine whether it's needed or valid,
# so detect support instead of hardcoding it.
# The libraries Odoo core imports stay at the image's versions: upgrading them
# broke Odoo 17 (lxml.html.clean), 19 and 20 (cryptography, pypdf).
RUN --mount=type=cache,target=/root/.cache/pip \
    PIP_BREAK_FLAG=""; \
    pip3 install --help 2>&1 | grep -q -- "--break-system-packages" && PIP_BREAK_FLAG="--break-system-packages"; \
    pip3 freeze 2>/dev/null | grep -iE '^(cryptography|pyopenssl|pypdf|pypdf2|lxml|lxml-html-clean|pillow|reportlab|werkzeug|psycopg2|gevent|greenlet|babel|docutils|libsass|rjsmin|markupsafe|zeep|passlib|pycairo|rlpycairo|python-ldap|psutil)==' > /tmp/odoo-core.txt; \
    pip3 install $PIP_BREAK_FLAG --ignore-installed -c /tmp/odoo-core.txt -r /tmp/requirements.txt

# addons/ mirrors /mnt/extra-addons/ — sparse-checked-out per .gitmodules'
# sparseCheckout keys (see scripts/setup-submodules.sh, applied by CI before
# this COPY runs). .gitmodules is the list; it is not repeated here, because
# a second copy only ever goes stale.
COPY --chown=odoo:odoo ./addons /mnt/extra-addons

COPY ./scripts/setup-odoo-modules.sh /tmp/setup-odoo-modules.sh
COPY ./scripts/check_column_drops.py /tmp/check_column_drops.py
COPY ./modules.cfg /tmp/modules.cfg
COPY ./entrypoint.sh /entrypoint.sh
COPY ./odoo.conf.template /etc/odoo/odoo.conf.template

RUN chmod +x /entrypoint.sh /tmp/setup-odoo-modules.sh && \
    chown odoo:odoo /tmp/setup-odoo-modules.sh

ENTRYPOINT ["/entrypoint.sh"]
CMD ["odoo", "-c", "/etc/odoo/odoo.conf"]
