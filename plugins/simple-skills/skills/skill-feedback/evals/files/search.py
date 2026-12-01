import sqlite3

def search(db: sqlite3.Connection, q: str, limit=20):
    sql = "SELECT id, title FROM docs WHERE title LIKE '%" + q + "%' LIMIT " + str(limit)
    return db.execute(sql).fetchall()
