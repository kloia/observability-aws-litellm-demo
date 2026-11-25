import os

import psycopg
from psycopg.rows import dict_row


def connect():
    # One short connection per unit of work: demo traffic is tiny and each query stays visible as a span.
    return psycopg.connect(os.environ["COOLFIX_DB_URL"], row_factory=dict_row)
