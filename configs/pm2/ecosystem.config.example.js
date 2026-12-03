// pm2 template for your own app. Server conventions:
//  - Listen ONLY on 127.0.0.1 (nginx is the only way in). Next standalone: HOSTNAME;
//    `next start`: -H 127.0.0.1. Note: with Next 16 and rewrites in the proxy/middleware,
//    `-H 127.0.0.1` breaks the rewrite's internal URL (500 with EPROTO): in that case
//    leave it on 0.0.0.0, which ufw blocks anyway.
//  - Project logs in its own folder, with timestamps, rotated by logrotate
//    (configs/logrotate/app-logs.example).
//  - Changing args/out_file/error_file does not take effect with `pm2 restart`:
//    pm2 delete <app> && pm2 start ecosystem.config.js && pm2 save
module.exports = {
  apps: [
    {
      name: "my-app",
      cwd: "/home/USERNAME/my-app",
      script: "node_modules/next/dist/bin/next",
      args: "start -p 3000 -H 127.0.0.1",
      env: { NODE_ENV: "production" },
      max_memory_restart: "600M",
      time: true,
      out_file: "/home/USERNAME/my-app/logs/out.log",
      error_file: "/home/USERNAME/my-app/logs/error.log",
    },
  ],
};
