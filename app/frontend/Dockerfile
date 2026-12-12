# "unprivileged" variant of the official nginx image: runs as a non-root
# user and listens on 8080 instead of 80.
FROM nginxinc/nginx-unprivileged:1.27-alpine

# Templates in this folder are processed at startup (env vars filled in)
COPY default.conf.template /etc/nginx/templates/default.conf.template
COPY html /usr/share/nginx/html

# Default for docker-compose; Kubernetes overrides it with the Service name
ENV BACKEND_URL=http://backend:8000

EXPOSE 8080 8081
