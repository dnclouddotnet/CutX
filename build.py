src=open('CutX.m').read()
assert '\nCUTX_SOURCE_END\n' not in src
open('install-cutx.sh','w').write(open('install.template.sh').read().replace('@@SOURCE@@',src.rstrip('\n')))
