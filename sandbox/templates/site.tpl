server {
    listen 80;
    server_name {{HOST}}.corp.internal;

    location / {
        proxy_pass http://{{IP}}:8080;
    }
}
