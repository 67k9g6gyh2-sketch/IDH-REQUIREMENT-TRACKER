-- Security advisor: pin the search path of the one helper that did not set it.
alter function app.csv(text) set search_path = '';
