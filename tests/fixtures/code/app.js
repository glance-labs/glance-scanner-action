const cp=require("child_process");
module.exports=(x)=>cp.exec("ls "+x);
eval(process.argv[2]);
