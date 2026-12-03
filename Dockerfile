ARG CHATWOOT_VERSION=v4.20.3
FROM chatwoot/chatwoot:${CHATWOOT_VERSION}-ce

LABEL org.opencontainers.image.title="Faberi Inbox"
LABEL org.opencontainers.image.description="Chatwoot Community Edition com a marca Faberi"
LABEL org.opencontainers.image.source="https://github.com/faberi-dev/inbox"

COPY branding/logo.svg /app/public/brand-assets/logo.svg
COPY branding/logo_dark.svg /app/public/brand-assets/logo_dark.svg
COPY branding/logo_thumbnail.svg /app/public/brand-assets/logo_thumbnail.svg
COPY branding/icons/ /app/public/
COPY branding/manifest.json /app/public/manifest.json
COPY branding/browserconfig.xml /app/public/browserconfig.xml

RUN sed -i "/- name: INSTALLATION_NAME/{n;s/.*/  value: 'Faberi'/;}" /app/config/installation_config.yml \
    && sed -i "/- name: BRAND_NAME/{n;s/.*/  value: 'Faberi'/;}" /app/config/installation_config.yml \
    && sed -i "/- name: BRAND_URL/{n;s#.*#  value: 'https://faberi.dev'#;}" /app/config/installation_config.yml \
    && sed -i "/- name: WIDGET_BRAND_URL/{n;s#.*#  value: 'https://faberi.dev'#;}" /app/config/installation_config.yml \
    && sed -i 's/SuperAdmin | Chatwoot/SuperAdmin | Faberi/g; s/alt="Chatwoot"/alt="Faberi"/g' /app/app/views/super_admin/application/_standalone.html.erb \
    && sed -i 's/link_to "Chatwoot"/link_to "Faberi"/g' /app/app/views/super_admin/application/_brand.html.erb \
    && grep -A1 -- '- name: INSTALLATION_NAME' /app/config/installation_config.yml | grep -q "value: 'Faberi'" \
    && grep -A1 -- '- name: BRAND_NAME' /app/config/installation_config.yml | grep -q "value: 'Faberi'"
