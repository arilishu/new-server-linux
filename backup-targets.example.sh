# What scripts/backup.sh backs up. Copy to ~/.config/server-baseline/backup-targets.sh
# (it is loaded with `source`, so it is bash).

# Postgres in Docker: container -> "logical_name:superuser". pg_dumpall (all
# the databases + roles of the instance).
declare -A PG_CONTAINERS=(
  ["my-postgres"]="main:postgres"
)

# MariaDB/MySQL in Docker: container -> database. Uses the root password the container
# has in its environment (MARIADB_ROOT_PASSWORD), so it is not duplicated here.
declare -A MYSQL_CONTAINERS=(
  ["site-db"]="site"
)

# Folders: "logical_name" -> path. What CANNOT be regenerated: .env, certificates,
# uploads, code that is not in git. Databases are handled above, not by copying db-data
# while running (MariaDB also leaves it unreadable for this user).
declare -A FILE_VOLUMES=(
  ["site"]="$HOME/site"
  ["my-app-config"]="$HOME/my-app"
)

# What to leave out of each tar (paths relative to the parent folder).
declare -A FILE_EXCLUDES=(
  ["site"]="site/db-data site/wp-content/cache"
  ["my-app-config"]="node_modules .next"
)
